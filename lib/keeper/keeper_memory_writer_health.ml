module Machine = Librarian_machine
module Store = Librarian_store
module Level = Librarian_level
module Last = Librarian_last
module Log_line = Librarian_log
module Digest = Agent_core.Checkpoint_objects
module Request_start = Keeper_request_start

let digest_json (digest : Digest.digest) = `String (digest :> string)

let alarm_token : Level.alarm -> string = function
  | E1 -> "E1"
  | E2 -> "E2"
  | E3 -> "E3"
  | E4 -> "E4"
  | E5 -> "E5"
  | W1 -> "W1"
  | W2 -> "W2"
  | W3 -> "W3"
;;

let level_token : Level.level -> string = function
  | Ok -> "ok"
  | Warn -> "warn"
  | Error -> "error"
;;

type act =
  | Act_resume
  | Act_adopt
  | Act_restart_reading
  | Act_skip_item
  | Act_skip_line

let act_token = function
  | Act_resume -> "resume"
  | Act_adopt -> "adopt"
  | Act_restart_reading -> "restart_reading"
  | Act_skip_item -> "skip_item"
  | Act_skip_line -> "skip_line"
;;

type state =
  | State_booting
  | State_retired
  | State_idle
  | State_asking
  | State_resting
  | State_refused_at_bottom
  | State_stopped of string

type snapshot_file =
  | Snapshot_present of
      { sha : string
      ; bytes : int
      }
  | Snapshot_fault of Librarian_snapshot_fault.t

type backlog =
  | No_open_store
  | Caught_up
  | Paused
  | Pending
  | Check_failed
[@@deriving enumerate]

type row =
  { state : state
  ; alarms : Level.alarm list
  ; backlog : backlog
  ; has_lane : bool option
  ; available_acts : act list
  ; pending_molt : Librarian_lifecycle.molt_trigger option
  ; pending_molt_categories : Keeper_memory_os_types.category list
  ; snapshot_file : snapshot_file option
  }

type section =
  | Section_none_in_process
  | Section_running of
      { error_count : int
      ; warn_count : int
      ; keepers : (string * row) list
      }

(* A paused reader still has unread turns. Only an ordinary, readable
   backlog can be intentionally paused. A broken log or an invalid setting
   still needs attention. *)
let backlog ~check ~config ~keeper store =
  let turns_path =
    Keeper_turn_log_store.path_for_keepers_dir
      ~keepers_dir:(Workspace.keepers_runtime_dir config)
      ~keeper_id:keeper
  in
  let reading =
    Librarian_unread.read_with_check ~check ~turns_path ~until:(First_with_items 1) (Store.tail store)
  in
  match reading with
  | Error _ | Ok { stop = (Unreadable_line _ | Unannounced_reset _); _ } -> Check_failed
  | Ok { stop = (Log_end | Limit_reached); _ } ->
    if not (Librarian_unread.has_unread reading) then Caught_up
    else
      (match Env_config.KeeperMemoryOs.librarian_config_state () with
       | Disabled -> Paused
       | Enabled | Invalid -> Pending)
;;

let position_json : Log_line.position -> Yojson.Safe.t = function
  | Before_first -> `String "before_first"
  | Through { line; within } ->
    `Assoc
      [ "line", `Int line
      ; ( "within"
        , `String
            (match within with
             | Whole -> "whole"
             | Item _ | Bound_item _ -> "item") )
      ]
;;

let log_id_json id = `String (Keeper_turn_log.Log_id.to_string id)

(* The turn log the tail names is the [observed] a [Restart_reading] sends
   when the position in that same file is lost (§12.4). *)
let tail_fields (tail : Log_line.line) =
  match tail with
  | Started { at; turn_log; _ } ->
    [ "last_line", `String "started"
    ; "last_line_at", `Float at
    ; "turn_log", log_id_json turn_log
    ; "covers_through", `String "before_first"
    ]
  | Committed { seq; at; turn_log; covers_through; _ } ->
    [ "last_line", `String "commit"
    ; "last_seq", `Int seq
    ; "last_line_at", `Float at
    ; "turn_log", log_id_json turn_log
    ; "covers_through", position_json covers_through
    ]
;;

(* Each kind is its constructor's name. A Skip line of the commit log names
   [turn_log_replaced] and [position_lost] the same way. *)
let input_fault_json : Librarian_unit.input_fault -> Yojson.Safe.t = function
  | Line_unreadable { offset } -> `Assoc [ "kind", `String "line_unreadable"; "offset", `Int offset ]
  | Turn_log_replaced { expected; observed } ->
    `Assoc
      [ "kind", `String "turn_log_replaced"
      ; "expected", log_id_json expected
      ; "observed", Option.fold ~none:`Null ~some:log_id_json observed
      ]
  | Position_lost { offset; length } ->
    `Assoc [ "kind", `String "position_lost"; "offset", `Int offset; "length", `Int length ]
  | Content_unreadable { line } -> `Assoc [ "kind", `String "content_unreadable"; "line", `Int line ]
;;

(* What each slot of the walk said to a reading ask no slot answered. *)
let rejection_fields : Librarian_slot_outcome.unanswered -> (string * Yojson.Safe.t) list =
  function
  | Silent (Unusable why) -> [ "answer_rejection", `String (Librarian_answer.rejection_kind why) ]
  | Silent (Not_called | Unavailable | Busy | Overdue | Lost) | Refused _ -> []
;;

let slots_json slots : Yojson.Safe.t =
  `List
    (List.map
       (fun ((key : Librarian_memory_lane.slot_key), outcome) ->
          `Assoc
            ([ "slot", `String key.id; "outcome", `String (Machine.unanswered_token outcome) ]
             @ rejection_fields outcome))
       slots)
;;

(* Each end is its constructor's name. The refusal E4 reads keeps the lane
   value its verdict was folded over, so it says whether that is the value
   declared now, as [fits_none] does for a room ask. It carries no
   [one_item] and no [silent]: it is always one item with no slot silent.

   Whether an end is about what the writer holds now is the alarms' to judge
   (§12.2), and the row asks them: [about_memory_now] and [about_lane_now]
   are the two halves of what turns E4 and E5 on. *)
let read_json (machine : Machine.t) : Last.read -> Yojson.Safe.t = function
  | Committed -> `Assoc [ "ended", `String "committed" ]
  | Refused_not_all_sized { basis; lane; slots } ->
    `Assoc
      [ "ended", `String "refused_not_all_sized"
      ; "about_memory_now", `Bool (Level.snapshot_held_now machine basis)
      ; "about_lane_now", `Bool (Level.lane_value_held_now machine lane)
      ; "slots", slots_json slots
      ]
  | Lane { one_item; silent; basis; slots } ->
    `Assoc
      [ "ended", `String "lane"
      ; "one_item", `Bool one_item
      ; "silent", `Bool silent
      ; "about_memory_now", `Bool (Level.snapshot_held_now machine basis)
      ; "slots", slots_json slots
      ]
  | Input_fault fault -> `Assoc [ "ended", `String "input_fault"; "fault", input_fault_json fault ]
  | Ask_failed failed -> `Assoc [ "ended", `String "ask_failed"; "failed", `String (Librarian_read_result.failed_to_string failed) ]
;;

let room_json (machine : Machine.t) : Last.room -> Yojson.Safe.t = function
  | Made -> `Assoc [ "ended", `String "made" ]
  | Unchanged -> `Assoc [ "ended", `String "unchanged" ]
  | Stale -> `Assoc [ "ended", `String "stale" ]
  | Not_judged -> `Assoc [ "ended", `String "not_judged" ]
  | Fits_none { memory; lane } ->
    `Assoc
      [ "ended", `String "fits_none"
      ; "about_memory_now", `Bool (Level.snapshot_held_now machine memory)
      ; "about_lane_now", `Bool (Level.lane_value_held_now machine lane)
      ]
;;

let asking_json (machine : Machine.t) =
  match machine.state with
  | Asking { asking; store = (_ : Store.t) } ->
    let admitted (declared : Machine.declared) = `Int (List.length declared.value.slots) in
    `Assoc
      [ "ask", `Int (Machine.Ticket.number asking.ask)
      ; "since", `Float asking.since
      ; "about_lane_now", `Bool (Level.lane_value_held_now machine asking.lane.value)
      ; "admitted_at_start", admitted asking.lane
      ; "admitted_now", Option.fold ~none:`Null ~some:admitted machine.lane
      ; ( "asked"
        , `String
            (match asking.asked with
             | Read (Read_range (_ : Librarian_width.width)) -> "range"
             | Read Read_item_alone -> "item_alone"
             | Room (_ : Librarian_room_result.asked) -> "room") )
      ]
  | Idle _ | Resting _ | Refused_at_bottom _ | Stopped _ -> `Null
;;

(* A stopped store names why in the words the Memory tools use, and the
   snapshot file as it is on disk: what an adoption has to name (§12.2). *)
let snapshot_fault_token : Librarian_snapshot_fault.t -> string = function
  | Absent -> "absent"
  | Not_a_snapshot_file -> "not_a_snapshot_file"
  | Not_read -> "not_read"
;;

let snapshot_file_json = function
  | Snapshot_present { sha; bytes } ->
    `Assoc [ "sha", `String sha; "bytes", `Int bytes ]
  | Snapshot_fault fault -> `Assoc [ "fault", `String (snapshot_fault_token fault) ]
;;

(* The stop in the words the Memory tools use, and the snapshot file as it is
   on disk. *)
let stopped_view ~keepers_dir ~keeper (stop : Store.stop) =
  let path =
    Keeper_memory_os_current_layout.path_for_keepers_dir
      ~keepers_dir
      ~keeper_id:keeper
  in
  let reason =
    Keeper_memory_writer_answer.unwritable_to_string
      (Keeper_memory_writer_answer.Store_stopped stop)
  in
  let snapshot_file =
    match Store.read_snapshot_bytes path with
    | Ok bytes ->
      Snapshot_present
        { sha = (Digest.digest_of_bytes bytes :> string); bytes = String.length bytes }
    | Error fault -> Snapshot_fault fault
  in
  reason, snapshot_file
;;

let stopped_fields (reason, snapshot_file) =
  [ "stop", `String reason; "snapshot_file", snapshot_file_json snapshot_file ]
;;

let compared_json kind ({ start; read_end; read_through } : Request_start.compared) =
  let rows_before =
    match start.rows_before with
    | None -> `Null
    | Some { from; last_turn } -> `Assoc [ "from", `Int from; "last_turn", `Int last_turn ]
  in
  `Assoc
    [ "kind", `String kind
    ; "sends_from", `Int start.message
    ; "rows_before", rows_before
    ; "read_end", `Int read_end
    ; "read_through", Option.fold ~none:`Null ~some:(fun turn -> `Int turn) read_through
    ]
;;

(* Where the Keeper's latest request started against the read end (§11.3).
   Each kind is its constructor's name. *)
let request_json : Request_start.standing -> Yojson.Safe.t = function
  | Unknown_until_next_request -> `Assoc [ "kind", `String "unknown_until_next_request" ]
  | View_unavailable -> `Assoc [ "kind", `String "view_unavailable" ]
  | No_read_end -> `Assoc [ "kind", `String "no_read_end" ]
  | Not_behind compared -> compared_json "not_behind" compared
  | Behind compared -> compared_json "behind" compared
  | Not_comparable unresolved ->
    `Assoc
      [ "kind", `String "not_comparable"
      ; ( "cause"
        , match (unresolved : Request_start.unresolved) with
          | Other_trace -> `Assoc [ "kind", `String "other_trace" ]
          | Handoff_list -> `Assoc [ "kind", `String "handoff_list" ]
          | Reset_between { offset } ->
            `Assoc [ "kind", `String "reset_between"; "offset", `Int offset ]
          | Log_end_unread -> `Assoc [ "kind", `String "log_end_unread" ]
          | Lines_unread -> `Assoc [ "kind", `String "lines_unread" ] )
      ]
;;

let state_token_of : state -> string = function
  | State_booting -> "booting"
  | State_retired -> "retired"
  | State_idle -> "idle"
  | State_asking -> "asking"
  | State_resting -> "resting"
  | State_refused_at_bottom -> "refused_at_bottom"
  | State_stopped (_ : string) -> "stopped"
;;

type assessment =
  { level : Level.level
  ; input_fault : bool
  }

let shown ?(input_fault = false) ~(row : row) ~request fields =
  let alarms = row.alarms in
  let level = Level.level alarms in
  ( { level; input_fault }
  , `Assoc
      ([ "state", `String (state_token_of row.state)
       ; "level", `String (level_token level)
       ; "alarms", `List (List.map (fun alarm -> `String (alarm_token alarm)) alarms)
       ; "request", request_json request
       ]
       @ fields)
  , row )
;;

let available_acts_of_machine ~alarms (machine : Machine.t) : act list =
  let open_store =
    match machine.state with
    | Idle _ | Asking _ | Resting _ | Refused_at_bottom _ -> true
    | Stopped _ -> false
  in
  let can_resume =
    match machine.state with
    | Stopped _ | Resting _ | Refused_at_bottom _ -> true
    | Idle _ | Asking _ -> false
  in
  let can_adopt =
    match machine.state with
    | Stopped (Log_diverged _ | Log_unreadable) -> true
    | Stopped (Memory_unreadable | Store_unwritable | Raised _)
    | Idle _ | Asking _ | Resting _ | Refused_at_bottom _ -> false
  in
  let can_restart_reading =
    open_store
    &&
    match machine.last_read with
    | Some (Input_fault (Turn_log_replaced _ | Position_lost _)) -> true
    | Some
        ( Committed
        | Refused_not_all_sized _
        | Lane _
        | Ask_failed _
        | Input_fault (Line_unreadable _ | Content_unreadable _) )
    | None -> false
  in
  let can_skip_item =
    open_store
    && ((match machine.state with
         | Refused_at_bottom _ -> true
         | Idle _ | Asking _ | Resting _ | Stopped _ -> false)
        || List.mem Level.E2 alarms
        || List.mem Level.E4 alarms
        ||
        match machine.last_read with
        | Some (Input_fault (Content_unreadable _)) | Some (Refused_not_all_sized _) -> true
        | Some
            ( Committed
            | Lane _
            | Ask_failed _
            | Input_fault (Line_unreadable _ | Turn_log_replaced _ | Position_lost _) )
        | None -> false)
  in
  let can_skip_line =
    open_store
    &&
    match machine.last_read with
    | Some (Input_fault (Line_unreadable _)) -> true
    | Some
        ( Committed
        | Refused_not_all_sized _
        | Lane _
        | Ask_failed _
        | Input_fault (Turn_log_replaced _ | Position_lost _ | Content_unreadable _) )
    | None -> false
  in
  List.filter_map
    (fun (ok, name) -> if ok then Some name else None)
    [ can_resume, Act_resume
    ; can_adopt, Act_adopt
    ; can_restart_reading, Act_restart_reading
    ; can_skip_item, Act_skip_item
    ; can_skip_line, Act_skip_line
    ]
;;

let acts_field (row : row) =
  "available_acts", `List (List.map (fun act -> `String (act_token act)) row.available_acts)
;;

let molt_fields (row : row) =
  [ ( "pending_molt"
    , Option.fold ~none:`Null ~some:Librarian_lifecycle.molt_trigger_to_json row.pending_molt )
  ; ( "pending_molt_categories"
    , `List
        (List.map
           (fun category -> `String (Keeper_memory_os_types.category_to_string category))
           row.pending_molt_categories) )
  ]
;;

(* The row of a writer that holds no machine: nothing can be done to it and
   it holds no molt request. *)
let without_machine state alarms =
  { state
  ; alarms
  ; backlog = No_open_store
  ; has_lane = None
  ; available_acts = []
  ; pending_molt = None
  ; pending_molt_categories = []
  ; snapshot_file = None
  }
;;

(* The row passes the view it shows to the standing, so the standing is
   about the read end the row names and reading the row makes no writer. A
   writer without an open store has no view. *)
let open_fields store =
  tail_fields (Store.tail store)
  @ [ ( "memory"
      , `Assoc
          [ "snapshot", digest_json (Log_line.snapshot_after (Store.tail store))
          ; "facts", `Int (List.length (Store.memory store).facts)
          ] )
    ]
;;

let row_with_level ~check ~config ~keepers_dir ~keeper
  : Librarian_writer.held -> assessment * Yojson.Safe.t * row
  = function
  | Held_booting ->
    let row = without_machine State_booting (Level.alarms Booting) in
    shown
      ~row
      ~request:(Request_start.standing ~config ~keeper_name:keeper None)
      (("unread", `Null) :: acts_field row :: molt_fields row)
  | Held_retired ->
    let row = without_machine State_retired (Level.alarms Retired) in
    shown
      ~row
      ~request:(Request_start.standing ~config ~keeper_name:keeper None)
      (acts_field row :: molt_fields row)
  | Held machine ->
    (* An open store shows where reading stands and Memory; a stopped one
       shows why it stopped. *)
    let store, place, state, snapshot_file =
      match machine.state with
      | Stopped stop ->
        let ((reason, snapshot_file) as view) = stopped_view ~keepers_dir ~keeper stop in
        None, stopped_fields view, State_stopped reason, Some snapshot_file
      | Idle { store; seen_turns = (_ : Machine.turn_version option) } ->
        Some store, open_fields store, State_idle, None
      | Asking { store; asking = (_ : Machine.asking) } ->
        Some store, open_fields store, State_asking, None
      | Resting store -> Some store, open_fields store, State_resting, None
      | Refused_at_bottom store ->
        Some store, open_fields store, State_refused_at_bottom, None
    in
    let backlog = Option.fold ~none:No_open_store ~some:(backlog ~check ~config ~keeper) store in
    (* The health JSON has always treated an unreadable boundary as unread.
       Keep that and the alarm predicate separate from evidence of actual work. *)
    let unread, due =
      match backlog with
      | No_open_store -> `Null, false
      | Caught_up -> `Bool false, false
      | Paused -> `Bool true, false
      | Pending | Check_failed -> `Bool true, true
    in
    let has_lane = Option.is_some machine.lane in
    let request =
      Request_start.standing_with_check
        ~check
        ~config
        ~keeper_name:keeper
        (Option.map (fun store -> Librarian_writer.view (Store.tail store)) store)
    in
    let request_behind =
      match (request : Request_start.standing) with
      | Behind _ -> true
      | Unknown_until_next_request | View_unavailable | No_read_end | Not_behind _ | Not_comparable _ ->
        false
    in
    let alarms =
      Level.alarms (Running { machine; unread = due; request_behind })
    in
    let row =
      { state
      ; alarms
      ; backlog
      ; has_lane = Some has_lane
      ; available_acts = available_acts_of_machine ~alarms machine
        (* The label the next molt ask will carry; the other held reasons are
           discharged by the same ask. *)
      ; pending_molt = Pending_molt_lattice.primary machine.pending_molt
      ; pending_molt_categories =
          (match machine.pending_molt_categories with
           | None -> []
           | Some ((_ : Librarian_lifecycle.molt_trigger option), categories) -> categories)
      ; snapshot_file
      }
    in
    shown
      ~input_fault:(match machine.last_read with
        | Some (Input_fault _) -> true
        | Some (Committed | Refused_not_all_sized _ | Lane _ | Ask_failed _) | None -> false)
      ~row
      ~request
      ([ "unread", unread
       ; "lane", `Bool has_lane
       ; "asking", asking_json machine
       ; "last_read", Option.fold ~none:`Null ~some:(read_json machine) machine.last_read
       ; "last_room", Option.fold ~none:`Null ~some:(room_json machine) machine.last_room
       ; "read_alone", `Bool machine.read_alone
       ; acts_field row
       ]
       @ molt_fields row
       @ place)
;;

(* §8.6: a registered Keeper's writer is made by its first turn or by the
   first pulse. Until then no store of its was opened here, which is what
   [Held_booting] says, and reading the row makes no writer. *)
let held_by_keeper ~config writers =
  let made = Librarian_writers.held writers in
  let not_made =
    List.filter_map
      (fun keeper ->
         if List.mem_assoc keeper made
         then None
         else Some (keeper, Librarian_writer.Held_booting))
      (Keeper_memory_writers.registered ~base_path:config.Workspace.base_path)
  in
  made @ not_made
;;

(* The rows of the table sorted by Keeper name, each with its level, its
   JSON and its typed row, or [None] when this process runs no table. *)
let read_rows ~config =
  let { Keeper_memory_writers.keepers_dir; table; _ } =
    Keeper_memory_writers.binding ~base_path:config.Workspace.base_path
  in
  Option.map
    (fun writers ->
       let held =
         List.sort
           (fun ((a : string), (_ : Librarian_writer.held)) (b, (_ : Librarian_writer.held)) ->
              String.compare a b)
           (held_by_keeper ~config writers)
       in
       let read ~check =
         List.map
           (fun (keeper, machine) ->
              check ();
              let row = row_with_level ~check ~config ~keepers_dir ~keeper machine in
              check ();
              keeper, row)
           held
       in
       (* The worker already owns the CPU work. Read the held rows in
          one blocking job instead of dispatching each log window. The
          table and callbacks stay on the caller. Each window still takes
          and releases its own file lock. *)
       if Executor_pool_ref.in_worker_context () && not (List.is_empty held)
       then Eio_guard.run_in_systhread_with_cancel_check ~label:__FUNCTION__ read
       else read ~check:Fun.id)
    table
;;

let count_at wanted rows =
  List.length
    (List.filter
       (fun ((_ : string), ((seen : assessment), (_ : Yojson.Safe.t), (_ : row))) ->
          match seen.level, wanted with
          | Error, `Error | Warn, `Warn -> true
          | (Ok | Warn | Error), (`Error | `Warn) -> false)
       rows)
;;

(* Re-evaluate the current alarms on every read. A past refusal or a
   recovered store must not leave a permanent action request. *)
let grade rows =
  let errors =
    List.concat_map (fun (keeper, ((seen : assessment), _, (row : row))) ->
      List.filter_map (fun alarm ->
        let issue needs_action reason =
          Some (needs_action, keeper ^ "." ^ alarm_token alarm ^ "." ^ reason)
        in
        match (alarm : Level.alarm) with
        | E1 ->
          (match row.state with
           | State_stopped reason -> issue true reason
           | State_booting | State_retired | State_idle | State_asking
           | State_resting | State_refused_at_bottom -> issue true "store_stopped")
        | E2 -> issue true "refused_at_bottom"
        | E3 when seen.input_fault -> issue true "input_fault"
        | E3 -> issue false "ask_failed"
        | E4 -> issue false "read_refused"
        | E5 -> issue false "room_refused"
        | W1 | W2 | W3 -> None)
        row.alarms)
      rows
  in
  let actions = List.filter fst errors in
  let lines issues = `List (List.map (fun (_, reason) -> `String reason) issues) in
  let status =
    if actions <> [] then Health_status.Error
    else if errors <> [] then Health_status.Degraded
    else if rows = [] then Health_status.Idle
    else Health_status.Ok
  in
  [ "status", `String (Health_status.to_string status)
  ; "scope", `String "current_writer_errors"
  ; "status_reasons", lines errors
  ; "operator_action_required", `Bool (actions <> [])
  ; "operator_action_reasons", lines actions
  ]
;;

let section_json ~config =
  match read_rows ~config with
  | None -> `Assoc (("writers", `String "none_in_process") :: grade [])
  | Some rows ->
    `Assoc
      ([ "writers", `String "running"
       ; "error", `Int (count_at `Error rows)
       ; "warn", `Int (count_at `Warn rows)
       ; ( "keepers"
         , `List
             (List.map
                (fun (keeper, ((_ : assessment), row, (_ : row))) ->
                   `Assoc [ "keeper", `String keeper; "row", row ])
                rows) )
       ] @ grade rows)
;;

let section ~visible ~config =
  match read_rows ~config with
  | None -> Section_none_in_process
  | Some rows ->
    let rows = List.filter (fun (keeper, (_ : _)) -> visible keeper) rows in
    Section_running
      { error_count = count_at `Error rows
      ; warn_count = count_at `Warn rows
      ; keepers =
          List.map (fun (keeper, ((_ : assessment), (_ : Yojson.Safe.t), row)) -> keeper, row) rows
      }
;;

type keeper_writer =
  | Keeper_writer_none_in_process
  | Keeper_writer_none
  | Keeper_writer_active of row

let keeper_writer ~config { Keeper_memory_writers.keepers_dir; table; _ } =
  match table with
  | None -> fun (_ : string) -> Keeper_writer_none_in_process
  | Some writers ->
    let held = held_by_keeper ~config writers in
    fun keeper ->
      (match List.assoc_opt keeper held with
       | Some held ->
         let (_ : assessment), (_ : Yojson.Safe.t), row =
           row_with_level ~check:Fun.id ~config ~keepers_dir ~keeper held
         in
         Keeper_writer_active row
       | None -> Keeper_writer_none)
;;

let keeper_writer_kind = function
  | Keeper_writer_none_in_process -> "none_in_process"
  | Keeper_writer_none -> "no_writer"
  | Keeper_writer_active (_ : row) -> "writer"
;;

let keeper_writer_row = function
  | Keeper_writer_none_in_process | Keeper_writer_none -> None
  | Keeper_writer_active row -> Some row
;;
