module StringSet = Set.Make (String)

(* Why a line of the passage record delivered nothing. *)
type undelivered_reason =
  | Reason_receiver_refused
  | Reason_keeper_absent
  | Reason_operator_patch_required
  | Reason_owner_mismatch
  | Reason_patch_owner_inactive
  | Reason_addon_not_live
  | Reason_addon_ambiguous
  | Reason_goal_links_unread
  | Reason_no_group_member
  | Reason_self_running_loop
  | Reason_no_pointer
  | Reason_group_members_unread
  | Reason_keeper_owner_unread
  | Reason_quorum_short
  | Reason_gate_unread
  | Reason_gate_shut
  | Reason_writer_filtered
[@@deriving enumerate]

let undelivered_reason_of : Patchbay_passage.undelivered -> undelivered_reason =
  function
  | Patchbay_passage.Receiver_refused -> Reason_receiver_refused
  | Patchbay_passage.Withheld Patchbay_passage.Keeper_absent ->
      Reason_keeper_absent
  | Patchbay_passage.Withheld Patchbay_passage.Operator_patch_required ->
      Reason_operator_patch_required
  | Patchbay_passage.Withheld Patchbay_passage.Owner_mismatch ->
      Reason_owner_mismatch
  | Patchbay_passage.Withheld Patchbay_passage.Patch_owner_inactive ->
      Reason_patch_owner_inactive
  | Patchbay_passage.Withheld Patchbay_passage.Addon_not_live ->
      Reason_addon_not_live
  | Patchbay_passage.Withheld Patchbay_passage.Addon_ambiguous ->
      Reason_addon_ambiguous
  | Patchbay_passage.Withheld Patchbay_passage.Goal_links_unread ->
      Reason_goal_links_unread
  | Patchbay_passage.Withheld Patchbay_passage.No_group_member ->
      Reason_no_group_member
  | Patchbay_passage.Withheld Patchbay_passage.Self_running_loop ->
      Reason_self_running_loop
  | Patchbay_passage.Withheld Patchbay_passage.No_pointer -> Reason_no_pointer
  | Patchbay_passage.Withheld Patchbay_passage.Group_members_unread ->
      Reason_group_members_unread
  | Patchbay_passage.Withheld Patchbay_passage.Keeper_owner_unread ->
      Reason_keeper_owner_unread
  | Patchbay_passage.Withheld Patchbay_passage.Quorum_short ->
      Reason_quorum_short
  | Patchbay_passage.Withheld Patchbay_passage.Gate_unread ->
      Reason_gate_unread
  | Patchbay_passage.Withheld Patchbay_passage.Gate_shut -> Reason_gate_shut
  | Patchbay_passage.Withheld Patchbay_passage.Writer_filtered -> Reason_writer_filtered

let undelivered_reason_name = function
  | Reason_receiver_refused -> "RECEIVER_REFUSED"
  | Reason_keeper_absent -> "KEEPER_ABSENT"
  | Reason_operator_patch_required -> "OPERATOR_PATCH_REQUIRED"
  | Reason_owner_mismatch -> "OWNER_MISMATCH"
  | Reason_patch_owner_inactive -> "PATCH_OWNER_INACTIVE"
  | Reason_addon_not_live -> "ADDON_NOT_LIVE"
  | Reason_addon_ambiguous -> "ADDON_AMBIGUOUS"
  | Reason_goal_links_unread -> "GOAL_LINKS_UNREAD"
  | Reason_no_group_member -> "NO_GROUP_MEMBER"
  | Reason_self_running_loop -> "SELF_RUNNING_LOOP"
  | Reason_no_pointer -> "NO_POINTER"
  | Reason_group_members_unread -> "GROUP_MEMBERS_UNREAD"
  | Reason_keeper_owner_unread -> "KEEPER_OWNER_UNREAD"
  | Reason_quorum_short -> "QUORUM_SHORT"
  | Reason_gate_unread -> "GATE_UNREAD"
  | Reason_gate_shut -> "GATE_SHUT"
  | Reason_writer_filtered -> "WRITER_FILTERED"

(* What became of one passage line. Why an undelivered line delivered
   nothing is [undelivered_reason]. *)
type passage_line_outcome =
  | Line_delivered
  | Line_already_held
  | Line_undelivered
[@@deriving enumerate]

let passage_line_outcome_of : Patchbay_passage.outcome -> passage_line_outcome =
  function
  | Patchbay_passage.Delivered _ -> Line_delivered
  | Patchbay_passage.Already_held _ -> Line_already_held
  | Patchbay_passage.Refused _ | Patchbay_passage.Not_delivered _ ->
      Line_undelivered

let passage_line_outcome_name = function
  | Line_delivered -> "DELIVERED"
  | Line_already_held -> "ALREADY_HELD"
  | Line_undelivered -> "UNDELIVERED"

let passage_line_keeper (line : Patchbay_passage.t) =
  match line.receiver with
  | Patchbay_passage.Keeper { name; wake = _ }
  | Patchbay_passage.Connector_turn { keeper = name }
  | Patchbay_passage.Connector_reply { keeper = name }
  | Patchbay_passage.Tool_run { keeper = name } ->
      Some name
  | Patchbay_passage.Addon_refresh _
  | Patchbay_passage.Addon_act _
  | Patchbay_passage.Panel _
  | Patchbay_passage.Walk _
  | Patchbay_passage.Cable_end _ ->
      None

(* The channel of a post that called the owner. Every other event names its
   record in [subject_key]. *)
let passage_line_channel (line : Patchbay_passage.t) =
  match line.envelope.fact with
  | Patchbay_signal.Owner_mentioned { channel_id } -> Some channel_id
  | Patchbay_signal.Tool_called _
  | Patchbay_signal.Tool_succeeded _
  | Patchbay_signal.Tool_failed _
  | Patchbay_signal.Turn_closed
  | Patchbay_signal.Approval _
  | Patchbay_signal.Task_submitted
  | Patchbay_signal.Task_created
  | Patchbay_signal.Task_transitioned _
  | Patchbay_signal.Goal_phase_changed _
  | Patchbay_signal.Goal_measured | Patchbay_signal.Goal_criterion_reviewed
  | Patchbay_signal.Verification_verdict _
  | Patchbay_signal.Addon_output_committed _
  | Patchbay_signal.Addon_exact_requested _
  | Patchbay_signal.Addon_action_completed _
  | Patchbay_signal.Schedule_tick _
  | Patchbay_signal.Group_all_idle
  | Patchbay_signal.Board_post_published
  | Patchbay_signal.Board_comment_published
  | Patchbay_signal.Board_upvoted
  | Patchbay_signal.Panel_settled
  | Patchbay_signal.Panel_degraded
  | Patchbay_signal.Walk_ended _
  | Patchbay_signal.Check_ended _
  | Patchbay_signal.Connector_message _
  | Patchbay_signal.Connector_answer _
  | Patchbay_signal.Tool_input _ ->
      None

let passage_line_refusal (line : Patchbay_passage.t) =
  match line.outcome with
  | Patchbay_passage.Refused { detail } -> Some detail
  | Patchbay_passage.Delivered _
  | Patchbay_passage.Already_held _
  | Patchbay_passage.Not_delivered _ ->
      None

(* A line as its reader may see it: what a receiver said when it refused can
   name a host path. *)
let passage_line_for_reader ~sanitize (line : Patchbay_passage.t) =
  match line.outcome with
  | Patchbay_passage.Refused { detail } ->
      {
        line with
        Patchbay_passage.outcome =
          Patchbay_passage.Refused { detail = sanitize detail };
      }
  | Patchbay_passage.Delivered _
  | Patchbay_passage.Already_held _
  | Patchbay_passage.Not_delivered _ ->
      line

(* The rows a cable added to Keeper queues that a queue still holds, and the
   running turns that took some of them. *)
type cable_waiting_view = {
  waiting_rows : int;
  waiting_oldest_at : float option;
  waiting_turns : Patchbay_passage.turn list;
}

(* What the passage record says a cable did. *)
type cable_passage_view = {
  undelivered : Patchbay_passage.undelivered_count list;
  cable_waiting : cable_waiting_view option;
      (* [None]: the queue of a Keeper the cable added a row for, or the day
         file that names the row, was not read. *)
  recent_deliveries : Patchbay_passage.delivery_slot list;
      (* The half hours of the last day in which it delivered, oldest
         first. *)
}

(* A line of a cable's log with what the Keeper's queue says of the row the
   line added, read when the log is asked for. *)
type passage_line_view = {
  passage_line : Patchbay_passage.t;
  turn : Keeper_patchbay_turns.observation;
  in_queue : bool option;
      (* [None]: the line added no row to a Keeper's queue, or that queue was
         not read. *)
}

type passage_page = {
  cursor : string option;
  outcome : passage_line_outcome option;
  search : string option;
  since : float option;
  until : float option;
}

type cable_lines_view = {
  newest_lines : passage_line_view list;
  delivery_keepers : string list;
  lines_total : int;
  current_cursor : string option;
  next_cursor : string option;
  lines_waiting : cable_waiting_view option;
      (* The cable's rows as [cable_waiting] counts them. A line older than
         [newest_lines] can have a row in a queue too. *)
  lines_unread_queues : string list;
      (* The Keepers the cable added a row for whose queue was not read. *)
}

(* What the passage record and the Keepers' queues say about every cable,
   read once for an answer. *)
type passages = {
  passage_reading : (Patchbay_passage_store.reading, string) result;
  rows_waiting : (Patchbay_passage.waitings, string) result;
  rows_pending : Keeper_patchbay_turns.queue_sample option Patchbay_passage.Row_map.t;
      (* The rows the queues that were read hold, by Keeper and event id. *)
  queues_unread : StringSet.t;
      (* The Keepers whose queue was not read. *)
}

(* For a patch that never ran: a shipped template. *)
let no_passages =
  {
    passage_reading =
      Ok
        {
          Patchbay_passage_store.tallies = Patchbay_passage.no_tallies;
          slots = Patchbay_passage.no_slot_counts;
          oldest_at = None;
          unreadable_lines = 0;
        };
    rows_waiting = Ok Patchbay_passage.no_waiting;
    rows_pending = Patchbay_passage.Row_map.empty;
    queues_unread = StringSet.empty;
  }

(* The rows of [keeper_name]'s queue a cable can have added, by the event id
   the passage record names each with ({!Patchbay_keeper_delivery.cable_event_id}).
   Only a row some passage line names is counted, and a schedule no cable
   wakes for has no such line. A row stays in the queue until the turn that
   took it ends, so the running turn's rows are among them. An old line may
   name a Keeper that can no longer exist, and such a Keeper has no queue. *)
let pending_with_turn ~base_path keeper_name =
  match
    match Keeper_id.Keeper_name.of_string keeper_name with
    | Ok (_ : Keeper_id.Keeper_name.t) ->
        Keeper_registry_event_queue.snapshot_result ~base_path keeper_name
    | Error (_ : string) -> Ok Keeper_event_queue.empty
  with
  | Error _ as error -> error
  | Ok queue ->
      let module Turns = Keeper_patchbay_turns in
      let entry = Keeper_registry.get ~base_path keeper_name in
      let observed_at = Time_compat.now () in
      (* The queue is an immutable value. If it changed while we inspected
         the registry, keep the original row membership but don't join it
         to a turn observed against another queue. *)
      let consistent =
        Option.fold ~none:true
          ~some:(fun (e : Keeper_registry.registry_entry) -> Atomic.get e.event_queue == queue)
          entry
      in
      let current =
        Option.bind entry (fun (e : Keeper_registry.registry_entry) ->
          Option.map (fun (turn : Keeper_registry.turn_observation) ->
            let running_ref = Ids.Turn_ref.make
                ~trace_id:(Keeper_id.Trace_id.to_string e.meta.runtime.trace_id)
                ~absolute_turn:turn.turn_id in
            let wake_source, events =
              match turn.wake with
              | Chat_request -> Turns.Direct_request, StringSet.empty
              | Proactive_tick -> Turns.Cadence, StringSet.empty
              | Woken payloads ->
                  Turns.Queued_input,
                  StringSet.of_list (List.filter_map Patchbay_keeper_delivery.cable_event_id payloads)
            in
            let run = { Turns.running_ref; started_at = turn.started_at } in
            events, { Turns.run; wake_source; pending_tools = turn.active_tool_count })
            e.current_turn_observation)
      in
      let snapshot event_id =
        if not consistent then None
        else
          let state =
            match current with
            | Some (events, turn) when StringSet.mem event_id events -> Turns.Receiving turn
            | Some (_, turn) -> Turns.Waiting (Some turn)
            | None -> Turns.Waiting None
          in
          Some { Turns.observed_at; state }
      in
      Ok
        (List.filter_map
           (fun (stimulus : Keeper_event_queue.stimulus) ->
             Option.map
               (fun event_id ->
                 let sample = snapshot event_id in
                 let active = Option.bind sample Turns.receiving in
                 {
                   Patchbay_passage.keeper = keeper_name;
                   event_id;
                   arrived_at = stimulus.arrived_at;
                   turn_started_at = Option.map (fun (a : Keeper_patchbay_turns.running) -> a.started_at) active;
                 }, sample)
               (Patchbay_keeper_delivery.cable_event_id stimulus.payload))
           (Keeper_event_queue.to_list queue))
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Error (Printexc.to_string exn)

let pending_patchbay_rows ~base_path keeper_name =
  Result.map (List.map fst) (pending_with_turn ~base_path keeper_name)

let load_passages_for ~(config : Workspace_utils.config) ~recipients : passages =
  let masc_root = Workspace.masc_dir config in
  match Patchbay_passage_store.read ~masc_root ~now:(Time_compat.now ()) with
  | Error _ as passage_reading -> { no_passages with passage_reading }
  | Ok reading ->
      (* Only a Keeper some cable added a row for can hold a cable's row. *)
      let keepers =
        StringSet.of_list (recipients reading)
      in
      let pending, queues_unread =
        StringSet.fold
          (fun keeper (pending, unread) ->
            match pending_with_turn ~base_path:config.base_path keeper with
            | Ok rows -> (List.rev_append rows pending, unread)
            | Error detail ->
                Log.Keeper.warn
                  "graphql_patchbay: keeper queue not read keeper=%s: %s"
                  keeper detail;
                (pending, StringSet.add keeper unread))
          keepers ([], StringSet.empty)
      in
      {
        passage_reading = Ok reading;
        rows_waiting = Patchbay_passage_store.waiting ~masc_root ~pending:(List.map fst pending);
        rows_pending =
          List.fold_left
            (fun rows ((row : Patchbay_passage.queued_row), sample) ->
              Patchbay_passage.Row_map.add (row.keeper, row.event_id) sample rows)
            Patchbay_passage.Row_map.empty pending;
        queues_unread;
      }

let load_passages ~config =
  load_passages_for ~config ~recipients:(fun reading ->
    Patchbay_passage.row_keepers reading.tallies)

(* The Keepers a line under the cable id with [ends] added a row for. *)
let row_keepers_at (reading : Patchbay_passage_store.reading) ~patch_id
    ~cable_id ~ends =
  Option.fold ~none:[]
    ~some:(fun (tally : Patchbay_passage.tally) -> tally.row_keepers)
    (Patchbay_passage.tally_at reading.tallies ~patch_id ~cable_id ~ends)

(* The rows [held] finds among those still waiting. [None] when the queues
   were not read, or the queue of one of [row_keepers] was not: a row may
   wait there uncounted. *)
let rows_waiting_view (passages : passages) ~row_keepers held =
  match passages.rows_waiting with
  | Error _ -> None
  | Ok waiting ->
      if
        List.exists
          (fun keeper -> StringSet.mem keeper passages.queues_unread)
          row_keepers
      then None
      else
        Some
          (match held waiting with
          | None ->
              { waiting_rows = 0; waiting_oldest_at = None; waiting_turns = [] }
          | Some (held : Patchbay_passage.waiting) ->
              {
                waiting_rows = held.rows;
                waiting_oldest_at = Some held.oldest_at;
                waiting_turns = held.turns;
              })

(* When a cable last delivered and what, and its counts: of the lines under
   its id that were written with the two ends it has now
   ({!Patchbay_passage.tally_of}). A cable whose end was moved, or that took
   the id of a removed one, does not answer for the lines written before.
   Two cables under one id with the same two ends are the same cable: an end
   moved back, or a cable made again with the ends of the removed one,
   answers for those lines again. All three are [None] when the record was
   not read. *)
let project_cable_passage (passages : passages) ~patch_id
    ~(cable : Patchbay_signal.cable) =
  match passages.passage_reading with
  | Error _ -> (None, None, None)
  | Ok reading ->
      let tally = Patchbay_passage.tally_of reading.tallies ~patch_id cable in
      let cable_waiting =
        rows_waiting_view passages
          ~row_keepers:
            (Option.fold tally ~none:[]
               ~some:(fun (t : Patchbay_passage.tally) -> t.row_keepers))
          (fun waiting -> Patchbay_passage.waiting_of waiting ~patch_id cable)
      in
      let last =
        Option.bind tally (fun (t : Patchbay_passage.tally) ->
            t.last_delivered)
      in
      ( Option.map snd last,
        Option.map fst last,
        Some
          {
            undelivered =
              Option.fold tally ~none:[]
                ~some:(fun (t : Patchbay_passage.tally) -> t.undelivered);
            cable_waiting;
            recent_deliveries =
              Patchbay_passage.delivery_slots reading.slots ~patch_id cable;
          } )

(* Whether the row [line] added is in the Keeper's queue. [None] when the
   line added no row to a Keeper's queue, or that queue was not read. *)
let line_in_queue (passages : passages) (line : Patchbay_passage.t) =
  match Patchbay_passage.delivered_row line with
  | None -> None
  | Some (name, _) when StringSet.mem name passages.queues_unread -> None
  | Some key -> Some (Patchbay_passage.Row_map.mem key passages.rows_pending)

(* Search only identifiers already projected to this reader. *)
let matches (page : passage_page) =
  let needle = Option.value ~default:"" page.search |> String.trim |> String.lowercase_ascii in
  let contains text = String_util.contains_substring (String.lowercase_ascii text) needle in
  fun (line : Patchbay_passage.t) ->
    Option.fold ~none:true ~some:(( = ) (passage_line_outcome_of line.outcome)) page.outcome
    && (String.equal needle ""
        || contains line.envelope.subject_key
        || Option.fold ~none:false ~some:contains (passage_line_keeper line)
        || Option.fold ~none:false ~some:contains (passage_line_channel line)
        || Option.fold ~none:false ~some:contains (Patchbay_signal.verification_id line.envelope)
        || contains (Agent_core_sha256.hex line.envelope.event_id))

let view_cable_lines ~(config : Workspace_utils.config) ~reads_keeper ~page ~selection ~patch_id ~cable_id
    ~ends ~limit =
  let page = Option.value page
      ~default:{cursor = None; outcome = None; search = None; since = None; until = None} in
  match
    Patchbay_passage_store.page_at ~cursor:page.cursor ~since:page.since ~until:page.until
      ~accept:(matches page)
      ~masc_root:(Workspace.masc_dir config)
      ~now:(Time_compat.now ()) ~patch_id ~cable_id ~ends ~limit
  with
  | Error detail -> Error detail
  | Ok ({lines; current_cursor; next_cursor} : Patchbay_passage_store.page) -> (
      let passages = load_passages_for ~config ~recipients:(fun reading ->
          row_keepers_at reading ~patch_id ~cable_id ~ends) in
      match passages.passage_reading with
      | Error detail -> Error detail
      | Ok reading ->
          let row_keepers =
            row_keepers_at reading ~patch_id ~cable_id ~ends
          in
          let turn = Keeper_patchbay_turns.for_lines ~selection ~config ~reads_keeper
              ~pending:passages.rows_pending lines.newest in
          Ok
            {
              delivery_keepers = row_keepers;
              newest_lines =
                List.map
                  (fun passage_line ->
                    {
                      passage_line;
                      turn = turn passage_line;
                      in_queue = line_in_queue passages passage_line;
                    })
                  lines.newest;
              lines_total = lines.total;
              current_cursor;
              next_cursor;
              lines_waiting =
                rows_waiting_view passages ~row_keepers (fun waiting ->
                    Patchbay_passage.waiting_at waiting ~patch_id ~cable_id
                      ~ends);
              lines_unread_queues =
                List.filter
                  (fun keeper -> StringSet.mem keeper passages.queues_unread)
                  row_keepers;
            })
