type outcome =
  | Turn_ok
  | Turn_rested
  | Turn_failed

let outcome_of_decision (ended : Keeper_decision_outcome.t) =
  match ended with
  | Success | Checkpoint | Input_required -> Turn_ok
  | Failed -> Turn_failed
  | Rested -> Turn_rested
;;

type cause =
  | Scheduled
  | Reacted
  | Chat
  | Own

type tally =
  { ok : int
  ; rested : int
  ; failed : int
  }

type causes =
  { scheduled : int
  ; reacted : int
  ; chat : int
  ; own : int
  ; unknown : int
  }

type slot =
  { starts_at : int
  ; tally : tally
  ; causes : causes
  }

type answer =
  { at : float
  ; runtime_id : string
  }

type pulse =
  { known_since : float
  ; slots : slot list
  ; last_answer : answer option
  }

let slot_seconds = Half_hour_slots.seconds
let window_seconds = 86400
let slot_start = Half_hour_slots.start_of
let empty_tally = { ok = 0; rested = 0; failed = 0 }
let empty_causes = { scheduled = 0; reacted = 0; chat = 0; own = 0; unknown = 0 }

let count tally = function
  | Turn_ok -> { tally with ok = tally.ok + 1 }
  | Turn_rested -> { tally with rested = tally.rested + 1 }
  | Turn_failed -> { tally with failed = tally.failed + 1 }
;;

(* A missing cause remains unknown during live acquisition and restart. *)
let count_cause causes = function
  | Some Scheduled -> { causes with scheduled = causes.scheduled + 1 }
  | Some Reacted -> { causes with reacted = causes.reacted + 1 }
  | Some Chat -> { causes with chat = causes.chat + 1 }
  | Some Own -> { causes with own = causes.own + 1 }
  | None -> { causes with unknown = causes.unknown + 1 }
;;

let first_turn starts_at ~cause outcome =
  { starts_at
  ; tally = count empty_tally outcome
  ; causes = count_cause empty_causes cause
  }
;;

(* [slots] is newest first. A turn usually lands in the newest slot; a turn
   from another domain may end a little earlier than the last one recorded, so
   it is inserted where its slot belongs. *)
let rec add_turn starts_at ~cause outcome = function
  | [] -> [ first_turn starts_at ~cause outcome ]
  | slot :: older when slot.starts_at = starts_at ->
    { slot with
      tally = count slot.tally outcome
    ; causes = count_cause slot.causes cause
    }
    :: older
  | slot :: _ as slots when slot.starts_at < starts_at ->
    first_turn starts_at ~cause outcome :: slots
  | slot :: older -> slot :: add_turn starts_at ~cause outcome older
;;

(* Pruning forgets the turns before [horizon], so [known_since] moves up to
   it: a reader drawing further back sees unknown hours, not quiet ones. *)
let add_to_pulse pulse ~at ~cause outcome =
  let starts_at = slot_start at in
  let slots = add_turn starts_at ~cause outcome pulse.slots in
  let newest_slot =
    match slots with
    | newest :: _ -> newest.starts_at
    | [] -> starts_at
  in
  let horizon = newest_slot - window_seconds in
  { pulse with
    known_since = Float.max pulse.known_since (float_of_int horizon)
  ; slots = List.filter (fun slot -> slot.starts_at >= horizon) slots
  }
;;

let add_answer pulse answer =
  match pulse.last_answer with
  | Some known when known.at > answer.at -> pulse
  | Some _ | None -> { pulse with last_answer = Some answer }
;;

module Key = struct
  type t = string * string

  let compare (b1, k1) (b2, k2) =
    let c = String.compare b1 b2 in
    if c <> 0 then c else String.compare k1 k2
  ;;
end

module KeyMap = Map.Make (Key)

let state : pulse KeyMap.t Atomic.t = Atomic.make KeyMap.empty

let cause_of_channel channel ~schedule_due =
  match channel with
  | Keeper_world_observation.Reactive -> Reacted
  | Keeper_world_observation.Scheduled_autonomous -> if schedule_due then Scheduled else Own
;;

let cause_of_decision (decision : Keeper_world_observation.keeper_cycle_decision) =
  match decision.verdict with
  | Skip _ -> None
  | Run { reasons = first, rest } ->
    let schedule_due = List.mem Keeper_world_observation.Scheduled_automation_due (first :: rest) in
    Some (cause_of_channel decision.channel ~schedule_due)
;;

let logged_schedule : Keeper_turn_log.stimulus -> bool = function
  | Schedule _ -> true
  | Board _ | Board_routing_pending _ | Board_attention _ | Bootstrap | Tool_result _
  | Connector _ | Hitl _ | Ask _ | Completion_rejected _ | Completion_approved _
  | Task_cancelled _ | Workspace_message _ | Delegate _ | Fork _
  | Check_run _
  | Patchbay_event _ -> false
;;

let update ~base_path ~keeper_name ~at change =
  let key = base_path, keeper_name in
  let rec loop () =
    let current = Atomic.get state in
    let existing =
      match KeyMap.find_opt key current with
      | Some pulse -> pulse
      | None -> { known_since = at; slots = []; last_answer = None }
    in
    let next = KeyMap.add key (change existing) current in
    if Atomic.compare_and_set state current next then () else loop ()
  in
  loop ()
;;

let record ~base_path ~keeper_name ~at ?cause outcome =
  update ~base_path ~keeper_name ~at (fun pulse -> add_to_pulse pulse ~at ~cause outcome)
;;

let record_direct_decision ~base_path ~keeper_name ~at outcome ~append =
  (* Cancellation can reach the caller after the writer has committed.
     Updating the in-memory tally has no suspension point. *)
  Fun.protect append ~finally:(fun () ->
    record ~base_path ~keeper_name ~at ~cause:Chat (outcome_of_decision outcome))
;;

let note_answer ~base_path ~keeper_name ~at ~runtime_id =
  update ~base_path ~keeper_name ~at (fun pulse -> add_answer pulse { at; runtime_id })
;;

let get ~base_path ~keeper_name = KeyMap.find_opt (base_path, keeper_name) (Atomic.get state)

let window_first_slot = Half_hour_slots.first_of_day

let count_in_window ~now count (pulse : pulse) =
  let current_slot = slot_start now in
  let window_start = window_first_slot ~now in
  List.fold_left
    (fun total (slot : slot) ->
      if slot.starts_at >= window_start && slot.starts_at <= current_slot
      then total + count slot.tally
      else total)
    0
    pulse.slots
;;

let turns_in_window ~now pulse = count_in_window ~now (fun tally -> tally.ok + tally.failed) pulse
let failed_in_window ~now pulse = count_in_window ~now (fun tally -> tally.failed) pulse

type coverage =
  { as_of : float
  ; window_start : float
  ; target_keepers : int
  ; invalid_declarations : int
  ; observed_keepers : int
  ; complete_keepers : int
  ; latest_known_since : float option
  ; observed_turns : int option
  ; slot_turns : int list option
  }

let coverage ~base_path ~now ~keepers ~invalid_declarations =
  let pulses = Atomic.get state in
  let first = window_first_slot ~now in
  let window_start = Float.of_int first in
  let current_slot = slot_start now in
  let bins = Array.make Half_hour_slots.per_day 0 in
  let add_slot (slot : slot) =
    if slot.starts_at >= first && slot.starts_at <= current_slot then
      let i = (slot.starts_at - first) / slot_seconds in
      bins.(i) <- bins.(i) + slot.tally.ok + slot.tally.failed
  in
  let collect counts name =
    match KeyMap.find_opt (base_path, name) pulses with
    | Some pulse
      when Float.is_finite pulse.known_since && pulse.known_since <= now
           && (match pulse.slots with
               | [] -> true
               | newest :: _ -> newest.starts_at <= current_slot) ->
      let latest = Option.value ~default:pulse.known_since counts.latest_known_since in
      List.iter add_slot pulse.slots;
      { counts with
        observed_keepers = counts.observed_keepers + 1
      ; complete_keepers = counts.complete_keepers + Bool.to_int (pulse.known_since <= window_start)
      ; latest_known_since = Some (Float.max latest pulse.known_since)
      }
    | Some _ | None -> counts
  in
  let keepers = List.sort_uniq String.compare keepers in
  let counts = List.fold_left collect
    { as_of = now
    ; window_start
    ; target_keepers = List.length keepers + invalid_declarations
    ; invalid_declarations
    ; observed_keepers = 0
    ; complete_keepers = 0
    ; latest_known_since = None
    ; observed_turns = None
    ; slot_turns = None
    }
    keepers
  in
  if counts.observed_keepers = 0 then counts
  else
    { counts with
      observed_turns = Some (Array.fold_left (+) 0 bins)
    ; slot_turns =
        if counts.complete_keepers = counts.target_keepers
        then Some (Array.to_list bins)
        else None
    }
;;

let complete_turns coverage =
  if coverage.complete_keepers = coverage.target_keepers
  then coverage.observed_turns
  else None
;;

let slot_to_json { starts_at; tally = { ok; rested; failed }; causes } =
  let { scheduled; reacted; chat; own; unknown } = causes in
  `Assoc
    [ "starts_at", `Int starts_at
    ; "ok", `Int ok
    ; "rested", `Int rested
    ; "failed", `Int failed
    ; "scheduled", `Int scheduled
    ; "reacted", `Int reacted
    ; "chat", `Int chat
    ; "own", `Int own
    ; "unknown", `Int unknown
    ]
;;

let pulse_to_json ~known_since slots =
  `Assoc
    [ "known_since", `Float known_since
    ; "slots", `List (List.map slot_to_json slots)
    ]
;;

let recent_turns_json ~base_path ~keeper_name =
  match get ~base_path ~keeper_name with
  | None -> `Null
  | Some { known_since; slots; last_answer = _ } -> pulse_to_json ~known_since slots
;;

let seed ~base_path ~keeper_name pulse =
  let key = base_path, keeper_name in
  let rec loop () =
    let current = Atomic.get state in
    match KeyMap.find_opt key current with
    | Some _ -> ()
    | None ->
      let next = KeyMap.add key pulse current in
      if Atomic.compare_and_set state current next then () else loop ()
  in
  loop ()
;;

type sample =
  { at : float
  ; outcome : outcome
  ; cause : cause option
  ; answered_by : string option
  }

(* Every decision row carries [ts_unix]. A row of any event shows the log was
   being written at that time. *)
let row_time_of_fields fields =
  match List.assoc_opt "ts_unix" fields with
  | Some (`Float f) when Float.is_finite f -> Some f
  | Some (`Int i) -> Some (Float.of_int i)
  | Some (`Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) | None ->
    None
;;

(* The turn ref the turn log keys an [Opened] line by: the decision row's
   session trace and its absolute turn number. *)
let turn_ref_of_row json =
  match Json_util.get_string json "trace_id", Yojson.Safe.Util.member "turn_id" json with
  | Some trace_id, `Int absolute_turn ->
    Some (Ids.Turn_ref.to_string (Ids.Turn_ref.make ~trace_id ~absolute_turn))
  | Some _, _ | None, _ -> None
;;

(* Both lanes write an [event = "turn"] row and both record into the live
   pulse, so both seed it. [cause] is [None] for a row that names no lane,
   which is read past, and [Some None] for a turn whose retained records
   cannot name its cause, which counts as unknown. *)
let sample_of_row ~schedule_of_turn ~at json =
  let autonomous_cause () =
    let open Keeper_world_observation in
    match Option.bind (Json_util.get_string json "channel") channel_of_string with
    | None -> None
    | Some Reactive -> Some Reacted
    | Some Scheduled_autonomous ->
      (match Yojson.Safe.Util.member "wake_reasons" json with
       | `List reasons when List.for_all (function `String _ -> true | _ -> false) reasons ->
         let has reason =
           List.mem (`String (Keeper_world_observation_turn_types.turn_reason_to_string reason)) reasons
         in
         if has Scheduled_automation_due then Some Scheduled
         else if has Scheduled_autonomous_turn then Some Own
         else None
       | `Null ->
         (* Earlier rows kept the observation and a separate turn receipt. *)
         let observation = Yojson.Safe.Util.member "observation" json in
         let due_ready = match observation with
           | `Assoc _ -> Json_util.get_int observation "scheduled_automation_due_ready_count"
           | _ -> None in
         (match due_ready with
          | Some count when count > 0 -> Some Scheduled
          | _ -> Option.bind (turn_ref_of_row json) schedule_of_turn
                 |> Option.map (fun due -> cause_of_channel Scheduled_autonomous ~schedule_due:due))
       | _ -> None)
  in
  let cause =
    match Option.bind (Json_util.get_string json "execution_path")
            Keeper_unified_metrics_decision.execution_path_of_string with
    | Some Direct_turn -> Some (Some Chat)
    | Some Autonomous_cycle -> Some (autonomous_cause ())
    | None -> None
  in
  let ended = Option.bind (Json_util.get_string json "outcome") Keeper_decision_outcome.of_string in
  let outcome = Option.map outcome_of_decision ended in
  (* The row of a failed turn names the runtime it failed on, and the row of a
     turn that ended asking for input the one it asked from. *)
  let answered_by =
    match ended with
    | Some (Success | Checkpoint) ->
      Option.bind (Json_util.get_object json "provider_context") (fun context ->
        Json_util.get_string context "executed_runtime_id")
    | Some (Input_required | Failed | Rested) | None -> None
  in
  match Json_util.get_string json "event", outcome, cause with
  | Some "turn", Some outcome, Some cause -> Some { at; outcome; cause; answered_by }
  | _ -> None
;;

(* The tail a seed reads from each log. Measured 2026-11-09 on the live
   workspace, a day of the busiest keeper's log took 2,715 lines and 2.3 MB, so
   these reach back a day with room; a log longer than this is read to here and
   [known_since] says where the read stopped. *)
let seed_tail_max_bytes = 4 * 1024 * 1024
let seed_tail_max_lines = 10_000

(* One line of a decision log's tail, as the walk hands it to a reader. *)
type tail_line =
  | Unparsable_line  (** Not a JSON object. *)
  | Row of { fields : (string * Yojson.Safe.t) list; at : float option }
      (** A JSON object's fields. [at] is its [ts_unix], when it has one. *)

(* A missing log reads as an empty file read whole. *)
type 'a tail_reading =
  | Reaches_window_start of 'a list
      (** A row older than the window was read; items newest first. *)
  | Starts_inside_window of
      { items : 'a list  (** Newest first. *)
      ; oldest_row : float option  (** The oldest row read, of any event. *)
      ; whole_file : bool  (** The read reached the start of the file. *)
      }

let earliest a b =
  match a, b with
  | Some x, Some y -> Some (Float.min x y)
  | (Some _ as x), None | None, (Some _ as x) -> x
  | None, None -> None
;;

(* [Error] is a log that exists but could not be read. It says nothing about
   its turns, so the caller must not turn it into an empty answer. A row
   stamped after [now] is dropped: its slot would lie past every hour the TUI
   draws and would prune the day behind it. [item] sees every other line the
   window holds, newest first, including one that is not JSON or has no time. *)
let read_tail ~site ~item ~now ~window_start path =
  match
    Keeper_memory_recall.read_file_tail_lines_with_completion
      path
      ~max_bytes:seed_tail_max_bytes
      ~max_lines:seed_tail_max_lines
  with
  | Error exn_class ->
    Keeper_memory_recall.record_memory_recall_read_error ~site path exn_class;
    Error exn_class
  | Ok { lines; completion; from_file_start } ->
    (* [lines] runs oldest to newest; walk it newest first. A last line still
       being appended is not a row yet, so it is not read. *)
    let newest_first =
      match completion, List.rev lines with
      | Keeper_memory_recall.Complete, newest_first -> newest_first
      | Keeper_memory_recall.Partial_last_line, (_ :: older | ([] as older)) -> older
    in
    let keep items line =
      match item line with
      | Some value -> value :: items
      | None -> items
    in
    let rec collect items oldest_row = function
        | [] ->
          Starts_inside_window
            { items = List.rev items; oldest_row; whole_file = from_file_start }
        | line :: rest ->
          (match Yojson.Safe.from_string line with
           | exception Yojson.Json_error _ -> collect (keep items Unparsable_line) oldest_row rest
           | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
             collect (keep items Unparsable_line) oldest_row rest
           | `Assoc fields ->
             (match row_time_of_fields fields with
              | None -> collect (keep items (Row { fields; at = None })) oldest_row rest
              | Some at when at > now -> collect items oldest_row rest
              | Some at when at < window_start -> Reaches_window_start (List.rev items)
              | Some at ->
                collect
                  (keep items (Row { fields; at = Some at }))
                  (earliest oldest_row (Some at))
                  rest))
    in
    Ok (collect [] None newest_first)
;;

let pulse_of_samples ~known_since samples =
  List.fold_left
    (fun pulse { at; outcome; cause; answered_by } ->
       let pulse = add_to_pulse pulse ~at ~cause outcome in
       Option.fold answered_by ~none:pulse ~some:(fun runtime_id ->
         add_answer pulse { at; runtime_id }))
    { known_since; slots = []; last_answer = None }
    (List.rev samples)
;;

(* The turn log only grows, so the seed reads its tail as it reads a decision
   log's. Measured 2026-11-23 on the live workspace, the busiest keeper's turn
   log took 1.56 MB for its last 48 hours, so the decision log's bounds reach
   back past the window a turn can have opened in. *)
let turn_log_tail_max_bytes = seed_tail_max_bytes
let turn_log_tail_max_lines = seed_tail_max_lines

(* Schedule inputs of turns the turn log opened since a window before
   [window_start], keyed by turn ref: a turn that ended inside the window may
   have opened before it. A turn opened before the tail read, or a log that
   cannot be read, gives no schedule input evidence. *)
let logged_schedules ~config ~keeper_name ~window_start =
  let path =
    Keeper_turn_log_store.path_for_keepers_dir
      ~keepers_dir:(Workspace.keepers_runtime_dir config)
      ~keeper_id:keeper_name
  in
  let opened_since = window_start -. float_of_int window_seconds in
  let schedules = Hashtbl.create 256 in
  let add line =
    match Yojson.Safe.from_string line with
    | exception Yojson.Json_error _ -> ()
    | json ->
      (match Keeper_turn_log_codec.of_json json with
       | Ok (Keeper_turn_log.Opened { at; turn_ref; stimuli; _ }) when at >= opened_since ->
         Hashtbl.replace
           schedules
           (Ids.Turn_ref.to_string turn_ref)
           (List.exists logged_schedule stimuli)
       | Ok
           ( Keeper_turn_log.Opened _
           | Keeper_turn_log.Log_started _
           | Keeper_turn_log.Closed _
           | Keeper_turn_log.Reset _ )
       | Error _ -> ())
  in
  (match
     Keeper_memory_recall.read_file_tail_lines_with_completion
       path
       ~max_bytes:turn_log_tail_max_bytes
       ~max_lines:turn_log_tail_max_lines
   with
   | Ok { lines; completion = _; from_file_start = _ } -> List.iter add lines
   | Error exn_class ->
     Keeper_memory_recall.record_memory_recall_read_error
       ~site:"keeper_turn_pulse_seed_turn_log"
       path
       exn_class;
     Log.Keeper.warn
       ~keeper_name
       "turn pulse seed could not read the turn log, so scheduled-channel rows can lack schedule evidence");
  schedules
;;

(* The logs hold every turn since the oldest row read, so a reading is known
   from there; a row older than the window makes it the window start. With no
   row read it is known from [now]. *)
let read_decision_logs ~site ~item ~now ~window_start ~config ~keeper_name =
  let primary_path = Keeper_types_support.keeper_decision_log_path config keeper_name in
  let read path = read_tail ~site ~item ~now ~window_start path in
  let known_from oldest_row = Option.value oldest_row ~default:now in
  (* [newer] were read from the primary log, which begins where the rotated log
     ends. A rotated log read whole may still follow a [.2] or a deleted log,
     so its first row is as far back as the reading knows. *)
  let with_rotated ~newer ~newer_oldest =
    match read (primary_path ^ ".1") with
    | Error exn_class -> Error exn_class
    | Ok (Reaches_window_start older) -> Ok (window_start, newer @ older)
    | Ok (Starts_inside_window { items = older; oldest_row; whole_file = _ }) ->
      Ok (known_from (earliest oldest_row newer_oldest), newer @ older)
  in
  match read primary_path with
  | Error exn_class -> Error exn_class
  | Ok (Reaches_window_start items) -> Ok (window_start, items)
  | Ok (Starts_inside_window { items; oldest_row; whole_file = false }) ->
    Ok (known_from oldest_row, items)
  | Ok (Starts_inside_window { items; oldest_row; whole_file = true }) ->
    with_rotated ~newer:items ~newer_oldest:oldest_row
;;

let read_seed ~now ~config ~keeper_name =
  let window_start = now -. float_of_int window_seconds in
  (* The turn log is read only for a scheduled decision that needs input evidence. *)
  let schedules = lazy (logged_schedules ~config ~keeper_name ~window_start) in
  let schedule_of_turn turn_ref = Hashtbl.find_opt (Lazy.force schedules) turn_ref in
  let damaged = ref false in
  let reject () =
    damaged := true;
    None
  in
  let item = function
    | Unparsable_line | Row { at = None; _ } -> reject ()
    | Row { fields; at = Some at } ->
      let row = `Assoc fields in
      (match Json_util.get_string row "event" with
       | Some "turn" ->
         (match sample_of_row ~schedule_of_turn ~at row with
          | Some _ as sample -> sample
          | None -> reject ())
       | None | Some "" -> reject ()
       | Some _ -> None)
  in
  match
    read_decision_logs ~site:"keeper_turn_pulse_seed" ~item ~now ~window_start ~config
      ~keeper_name
  with
  | Ok (since, samples) -> Some ((if !damaged then now else since), samples)
  | Error (_ : Keeper_memory_recall_exn_class.t) -> None
;;

let seed_from_decision_log ?(now = Time_compat.now ()) ~config ~keeper_name () =
  let base_path = config.Workspace.base_path in
  match get ~base_path ~keeper_name with
  | Some _ -> ()
  | None ->
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      read_seed ~now ~config ~keeper_name
      |> Option.map (fun (known_since, samples) -> pulse_of_samples ~known_since samples))
    |> Option.iter (seed ~base_path ~keeper_name)
;;

(* Reading and parsing one Keeper's logs keeps a pool domain busy. The Keepers
   begin their first turns while this runs, and their work goes through the
   same pool, so the seed leaves a domain free where the pool has several. *)
let seed_max_fibers = 3

let seed_fibers () =
  match Domain_pool_ref.domain_count_opt () with
  | Some domains -> Int.max 1 (Int.min seed_max_fibers (domains - 1))
  | None -> 1
;;

let seed_all_from_decision_logs ?(now = Time_compat.now ()) ~config () =
  match Keeper_meta_store.keeper_names_result config with
  | Ok names ->
    Eio.Fiber.List.iter
      ~max_fibers:(seed_fibers ())
      (fun keeper_name -> seed_from_decision_log ~now ~config ~keeper_name ())
      names
  | Error _ -> ()
;;

let reset_for_tests () = Atomic.set state KeyMap.empty
