type logged =
  { opened_at : float
  ; closed : Keeper_turn_log.outcome option
  }

type error =
  | Log_unread of string
  | Log_moved
  | Line_undecodable of { offset : int }

let error_to_string = function
  | Log_unread detail -> "turn log unread: " ^ detail
  | Log_moved -> "turn log moved while it was read"
  | Line_undecodable { offset } -> Printf.sprintf "turn log line at %d does not decode" offset
;;

let ( let* ) = Result.bind

module Int_map = Map.Make (Int)
module String_map = Map.Make (String)

type start =
  | No_log
  | From of int

let window path ~from ~previous_row_wanted =
  match
    Fs_compat.read_private_jsonl_window_locked_result path ~from ~max_rows:1 ~previous_row_wanted
  with
  | Fs_compat.Private_file_succeeded value
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value; _ } -> Ok value
  | Fs_compat.Private_file_failed error
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; _ } ->
    Error (Log_unread (path ^ ": " ^ Fs_compat.Private_jsonl_rows.error_to_string error))
;;

(* The lowest turn number [turns] holds for each trace. *)
let lowest_by_trace turns =
  List.fold_left
    (fun lowest turn_ref ->
      let trace = Ids.Turn_ref.trace_id turn_ref in
      let number = Ids.Turn_ref.absolute_turn turn_ref in
      match String_map.find_opt trace lowest with
      | Some known when known <= number -> lowest
      | Some _ | None -> String_map.add trace number lowest)
    String_map.empty
    turns
;;

(* Runs under the log's lock on a blocking worker: it decodes and does not
   raise. A line that does not decode is not the one looked for; the forward
   read refuses it. A line of a trace the window does not name is never the
   start: a log that holds a Keeper made again under the same name would
   otherwise stop the walk before a window turn's line. *)
let starts_window ~since ~lowest row =
  match Keeper_turn_log_decode.row row with
  | Ok (Keeper_turn_log.Opened { at; turn_ref; _ }) ->
    at <= since
    &&
      (match String_map.find_opt (Ids.Turn_ref.trace_id turn_ref) lowest with
      | Some number -> Ids.Turn_ref.absolute_turn turn_ref <= number
      | None -> false)
  | Ok (Keeper_turn_log.Log_started _ | Keeper_turn_log.Closed _ | Keeper_turn_log.Reset _)
  | Error (Keeper_turn_log_decode.Not_json | Keeper_turn_log_decode.Malformed _) -> false
;;

(* A window that starts before the log does reads it from the first line. *)
let starts_before_log ~since first_rows =
  match String.index_opt first_rows '\n' with
  | None -> false
  | Some stop ->
    (match Keeper_turn_log_decode.row (String.sub first_rows 0 stop) with
     | Ok (Keeper_turn_log.Log_started { at; _ }) -> since < at
     | Ok (Keeper_turn_log.Opened _ | Keeper_turn_log.Closed _ | Keeper_turn_log.Reset _)
     | Error (Keeper_turn_log_decode.Not_json | Keeper_turn_log_decode.Malformed _) -> false)
;;

(* Walks back from [from] to the nearest line [accept] takes, one bounded
   locked read at a time. The predicate also stops a read after
   [scan_window_rows] lines; the line it stopped on is then not taken, and
   the next read walks back from it. The counter lives in one read's
   predicate, which runs on that read's worker only. *)
let rec walk_back path ~from ~accept =
  let walked = ref 0 in
  let wanted row =
    incr walked;
    accept row || !walked >= Keeper_turn_log_store.scan_window_rows
  in
  let* found = window path ~from ~previous_row_wanted:(Nearest_accepted wanted) in
  match found with
  | Fs_compat.Private_jsonl_window.Window_missing
  | Window_present { from_starts_row = false; _ } -> Error Log_moved
  | Window_present { from_starts_row = true; previous_row = None; _ } -> Ok (From 0)
  | Window_present { from_starts_row = true; previous_row = Some (offset, row); _ } ->
    if accept row then Ok (From offset) else walk_back path ~from:offset ~accept
;;

let start path ~since ~turns =
  let* first = window path ~from:0 ~previous_row_wanted:No_previous_row in
  match first with
  | Fs_compat.Private_jsonl_window.Window_missing -> Ok No_log
  | Window_present { rows_end = 0; _ } -> Ok No_log
  | Window_present { rows; _ } when starts_before_log ~since rows -> Ok (From 0)
  | Window_present { rows_end; _ } ->
    walk_back path ~from:rows_end ~accept:(starts_window ~since ~lowest:(lowest_by_trace turns))
;;

type scan =
  { opened_rev : (int * Ids.Turn_ref.t * float) list
  ; closed : Keeper_turn_log.outcome Int_map.t
  }

type stop =
  | Undecodable of int
  | Opened_after_window of scan

let turns_of { opened_rev; closed } =
  List.rev_map
    (fun (offset, turn_ref, opened_at) -> turn_ref, { opened_at; closed = Int_map.find_opt offset closed })
    opened_rev
;;

let read ~path ~since ~until ~turns =
  match turns with
  | [] -> Ok []
  | _ :: _ ->
  let* start = start path ~since ~turns in
  match start with
  | No_log -> Ok []
  | From from ->
    (* A turn that opens at or after [until] made no call before it, and
       every turn before it has its [Closed] line by then. *)
    let step scan (scanned : Keeper_turn_log_store.scanned) =
      match scanned.line with
      | Error (Keeper_turn_log_store.Not_json | Keeper_turn_log_store.Malformed _) ->
        Private_jsonl_scan.Stop (Undecodable scanned.at)
      | Ok (Keeper_turn_log.Opened { at; _ }) when at >= until ->
        Private_jsonl_scan.Stop (Opened_after_window scan)
      | Ok (Keeper_turn_log.Opened { at; turn_ref; _ }) ->
        Private_jsonl_scan.Continue
          { scan with opened_rev = (scanned.at, turn_ref, at) :: scan.opened_rev }
      | Ok (Keeper_turn_log.Closed { turn; outcome; _ }) ->
        Private_jsonl_scan.Continue { scan with closed = Int_map.add turn outcome scan.closed }
      | Ok (Keeper_turn_log.Log_started _ | Keeper_turn_log.Reset _) ->
        Private_jsonl_scan.Continue scan
    in
    (match
       Keeper_turn_log_store.fold_from path ~from ~init:{ opened_rev = []; closed = Int_map.empty }
         ~f:step
     with
     | Ok (Private_jsonl_scan.Reached_end scan)
     | Ok (Private_jsonl_scan.Stopped (Opened_after_window scan)) -> Ok (turns_of scan)
     | Ok (Private_jsonl_scan.Stopped (Undecodable offset)) -> Error (Line_undecodable { offset })
     | Error (Private_jsonl_scan.Scan_failed (Private_jsonl_scan.Read_failed { path; detail })) ->
       Error (Log_unread (path ^ ": " ^ detail))
     | Error
         ( Private_jsonl_scan.Scan_failed Private_jsonl_scan.Moved
         | Private_jsonl_scan.Not_a_row_start { from = (_ : int); length = (_ : int) } ) ->
       Error Log_moved)
;;
