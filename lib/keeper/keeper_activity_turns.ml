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

(* Runs under the log's lock on a blocking worker: it decodes and does not
   raise. A line that does not decode is not the one looked for; the forward
   read refuses it. *)
let opened_by ~since row =
  match Keeper_turn_log_decode.row row with
  | Ok (Keeper_turn_log.Opened { at; _ }) -> at <= since
  | Ok (Keeper_turn_log.Log_started _ | Keeper_turn_log.Closed _ | Keeper_turn_log.Reset _)
  | Error (Keeper_turn_log_decode.Not_json | Keeper_turn_log_decode.Malformed _) -> false
;;

(* Two locked reads: where the lines end, then the [Opened] line nearest
   before that end whose time is at or before [since]. *)
let start path ~since =
  let* first = window path ~from:0 ~previous_row_wanted:No_previous_row in
  match first with
  | Fs_compat.Private_jsonl_window.Window_missing -> Ok No_log
  | Window_present { rows_end = 0; _ } -> Ok No_log
  | Window_present { rows_end; _ } ->
    let* second =
      window path ~from:rows_end ~previous_row_wanted:(Nearest_accepted (opened_by ~since))
    in
    (match second with
     | Window_missing | Window_present { from_starts_row = false; _ } -> Error Log_moved
     | Window_present { from_starts_row = true; previous_row = Some (offset, (_ : string)); _ } ->
       Ok (From offset)
     | Window_present { from_starts_row = true; previous_row = None; _ } -> Ok (From 0))
;;

type scan =
  { opened_rev : (int * Ids.Turn_ref.t * float) list
  ; closed : Keeper_turn_log.outcome Int_map.t
  }

let read ~path ~since =
  let* start = start path ~since in
  match start with
  | No_log -> Ok []
  | From from ->
    let step scan (scanned : Keeper_turn_log_store.scanned) =
      match scanned.line with
      | Error (Keeper_turn_log_store.Not_json | Keeper_turn_log_store.Malformed _) ->
        Private_jsonl_scan.Stop scanned.at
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
     | Ok (Private_jsonl_scan.Reached_end { opened_rev; closed }) ->
       Ok
         (List.rev_map
            (fun (offset, turn_ref, opened_at) ->
              turn_ref, { opened_at; closed = Int_map.find_opt offset closed })
            opened_rev)
     | Ok (Private_jsonl_scan.Stopped offset) -> Error (Line_undecodable { offset })
     | Error (Private_jsonl_scan.Scan_failed (Private_jsonl_scan.Read_failed { path; detail })) ->
       Error (Log_unread (path ^ ": " ^ detail))
     | Error
         ( Private_jsonl_scan.Scan_failed Private_jsonl_scan.Moved
         | Private_jsonl_scan.Not_a_row_start { from = (_ : int); length = (_ : int) } ) ->
       Error Log_moved)
;;
