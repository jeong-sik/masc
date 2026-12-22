module Log = Keeper_turn_log
module Codec = Keeper_turn_log_codec

let file_name = "turns.jsonl"

let path_for_keepers_dir ~keepers_dir ~keeper_id =
  Filename.concat (Filename.concat keepers_dir keeper_id) file_name
;;

type open_turn =
  { opened : int
  ; turn_ref : Ids.Turn_ref.t
  ; baseline : Log.mark
  ; reset_since : bool
  }

type tail =
  | Nothing_written
  | Written of
      { rows_end : int
      ; point : Log.mark
      ; open_turn : open_turn option
      ; last : Log.line
      }

type undecodable = Keeper_turn_log_decode.undecodable =
  | Not_json
  | Malformed of Keeper_memory_os_types.wire_error

type read_error =
  | Read_failed of
      { path : string
      ; detail : string
      }
  | Row_undecodable of
      { offset : int
      ; reason : undecodable
      }
  | Log_start_missing
  | Moved_while_reading

let read_error_to_string = function
  | Read_failed { path; detail } -> Printf.sprintf "the turn log %s was not read: %s" path detail
  | Row_undecodable { offset; reason = Not_json } ->
    Printf.sprintf "the turn log line at byte %d is not JSON" offset
  | Row_undecodable { offset; reason = Malformed error } ->
    Printf.sprintf "the turn log line at byte %d: %s" offset
      (Keeper_memory_os_types.wire_error_to_string error)
  | Log_start_missing -> "the turn log has lines and none starts it"
  | Moved_while_reading -> "the turn log changed while its tail was read"
;;

let decode = Keeper_turn_log_decode.row

type scanned =
  { at : int
  ; past : int
  ; row : string
  ; line : (Log.line, undecodable) result
  }

(* A row comes without its line break. *)
let scanned ~at row = { at; past = at + String.length row + 1; row; line = decode row }

(* How many lines one locked read takes. An append waits for one such read
   at most. *)
let scan_window_rows = 256

(* A row carries a whole turn's inputs or its outcome. Decoded on the
   reading fiber, a window of them held the main domain for up to two
   seconds after each read (#57923), so the scan decodes them
   ({!Private_jsonl_scan.fold_decoded}). Decoding a row reads the row, and
   a task id it carries is checked against a shared compiled pattern, whose
   rejection counter and log line are safe across domains. *)
let fold path ~init ~f =
  Private_jsonl_scan.fold_decoded path ~rows_per_read:scan_window_rows ~decode:scanned ~init ~f
;;

let fold_from path ~from ~init ~f =
  Private_jsonl_scan.fold_from_decoded path ~from ~rows_per_read:scan_window_rows
    ~decode:scanned ~init ~f
;;

type turn_seen =
  | Not_yet
  | No_open_turn
  | Open_turn of open_turn

(* What a walk back from the end has found. The window reader hands over one
   row at a time, newest first, through a callback that can only answer "stop
   here", so the findings are kept beside it. *)
type unit_end =
  | Log_began
  | Turn_closed of Log.outcome
  | History_reset

let unit_end_of_line : Log.line -> unit_end option = function
  | Log_started _ -> Some Log_began
  | Closed { outcome; _ } -> Some (Turn_closed outcome)
  | Reset _ -> Some History_reset
  | Opened _ -> None
;;

type walk =
  { mutable row_end : int (* Where the row before the one last visited ends. *)
  ; mutable last : Log.line option
  ; mutable point : Log.mark option
  ; mutable unit_end : unit_end option (* The line [point] came from. *)
  ; mutable reset_seen : bool (* A reset newer than the row being visited. *)
  ; mutable turn : turn_seen
  ; mutable failure : read_error option
  }

let visit walk row =
  let offset = walk.row_end - String.length row - 1 in
  walk.row_end <- offset;
  match decode row with
  | Error reason ->
    walk.failure <- Some (Row_undecodable { offset; reason });
    true
  | Ok line ->
    (match walk.last with
     | None -> walk.last <- Some line
     | Some (_ : Log.line) -> ());
    (match walk.point, Log.boundary line with
     | None, (Starts_at mark | Ends_unit { next = mark; through = (_ : Log.mark) }) ->
       walk.point <- Some mark;
       walk.unit_end <- unit_end_of_line line
     | None, Moves_nothing | Some (_ : Log.mark), (Starts_at _ | Ends_unit _ | Moves_nothing) -> ());
    (match walk.turn, line with
     | Not_yet, Opened { baseline; turn_ref; _ } ->
       walk.turn <- Open_turn { opened = offset; turn_ref; baseline; reset_since = walk.reset_seen }
     | Not_yet, (Closed _ | Log_started _) -> walk.turn <- No_open_turn
     | Not_yet, Reset _ -> walk.reset_seen <- true
     | (No_open_turn | Open_turn _), (Log_started _ | Opened _ | Closed _ | Reset _) -> ());
    (match walk.point, walk.turn with
     | Some (_ : Log.mark), (No_open_turn | Open_turn _) -> true
     | None, (Not_yet | No_open_turn | Open_turn _) | Some _, Not_yet -> false)
;;

let window path ~from ~previous_row_wanted =
  match
    Fs_compat.read_private_jsonl_window_locked_result path ~from ~max_rows:1 ~previous_row_wanted
  with
  | Fs_compat.Private_file_succeeded window
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = window; _ } -> Ok window
  | Fs_compat.Private_file_failed error
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; _ } ->
    Error (Read_failed { path; detail = Fs_compat.Private_jsonl_rows.error_to_string error })
;;

let first_window path = window path ~from:0 ~previous_row_wanted:No_previous_row

let read_tail_from path first =
  let ( let* ) = Result.bind in
  match first with
  | Fs_compat.Private_jsonl_window.Window_missing -> Ok (Nothing_written, None)
  | Window_present { rows_end = 0; _ } -> Ok (Nothing_written, None)
  | Window_present { rows_end; rows = prefix; _ } ->
    let walk =
      { row_end = rows_end
      ; last = None
      ; point = None
      ; unit_end = None
      ; reset_seen = false
      ; turn = Not_yet
      ; failure = None
      }
    in
    let* second =
      match Fs_compat.read_private_jsonl_window_if_prefix_locked_result path
              ~prefix ~from:rows_end ~max_rows:1 ~previous_row_wanted:(Nearest_accepted (visit walk)) with
      | Private_file_succeeded (Some found)
      | Private_file_succeeded_with_cleanup_failure { value = Some found; _ } -> Ok found
      | Private_file_succeeded None | Private_file_succeeded_with_cleanup_failure { value = None; _ } ->
        Error Moved_while_reading
      | Private_file_failed error | Private_file_failed_with_cleanup_failure { error; _ } ->
        Error (Read_failed { path; detail = Fs_compat.Private_jsonl_rows.error_to_string error })
    in
    (match second with
     | Window_missing -> Error Moved_while_reading
     | Window_present { from_starts_row = false; _ } -> Error Moved_while_reading
     | Window_present { from_starts_row = true; previous_row; _ } ->
       (* The walk counted its own offsets down from the end. The reader says
          where the row it stopped at starts, or that it reached the first
          row. The two must agree before an offset is given out. *)
       let stopped_at =
         match previous_row with
         | Some (offset, (_ : string)) -> offset
         | None -> 0
       in
       if not (Int.equal stopped_at walk.row_end)
       then Error Moved_while_reading
       else (
         match walk.failure, walk.last, walk.point, walk.turn with
         | Some failure, _, _, _ -> Error failure
         | None, Some last, Some point, No_open_turn ->
           Ok (Written { rows_end; point; open_turn = None; last }, walk.unit_end)
         | None, Some last, Some point, Open_turn open_turn ->
           Ok (Written { rows_end; point; open_turn = Some open_turn; last }, walk.unit_end)
         | None, None, _, _ | None, Some _, None, _ | None, Some _, Some _, Not_yet ->
           Error Log_start_missing))
;;

let read_tail_and_unit_end path = Result.bind (first_window path) (read_tail_from path)
let read_tail path = Result.map fst (read_tail_and_unit_end path)

type continuation =
  | Continues_a_rolled_over_turn
  | No_rolled_over_turn

let continuation ~trace_id tail unit_end =
  match tail, unit_end with
  | Written { point; _ }, Some (Turn_closed Rolled_over) when String.equal point.trace trace_id ->
    Continues_a_rolled_over_turn
  | Written _, Some (Turn_closed Rolled_over)
  | ( Written _
    , Some
        ( Turn_closed
            ( Completed | Errored | Cancelled | Save_failed | Stale_save | Close_missing
            | Process_exited )
        | Log_began | History_reset ) )
  | Written _, None
  | Nothing_written, (Some _ | None) -> No_rolled_over_turn
;;

type append_error =
  | End_moved of
      { expected : int
      ; actual : int
      }
  | Directory_unavailable of
      { path : string
      ; detail : string
      }
  | Write_failed of
      { path : string
      ; detail : string
      }

type appended =
  { new_end : int
  ; last_at : int
  }

type start =
  { id : Log.Log_id.t
  ; at : float
  ; mark : Log.mark
  }

let start_of_window first =
  match first with
  | Fs_compat.Private_jsonl_window.Window_missing -> Ok None
  | Window_present { rows = ""; _ } -> Ok None
  | Window_present { rows; _ } ->
    (* One complete line and its line break. *)
    (match decode (String.sub rows 0 (String.length rows - 1)) with
     | Error reason -> Error (Row_undecodable { offset = 0; reason })
     | Ok (Log_started { id; at; mark }) -> Ok (Some { id; at; mark })
     | Ok (Opened _ | Closed _ | Reset _) -> Error Log_start_missing)
;;

let read_start path = Result.bind (first_window path) start_of_window

type reader =
  { path : string
  ; start : start
  ; prefix : string
  ; rows_end : int
  ; length : int
  }

let read_for_scan path =
  let ( let* ) = Result.bind in
  let* first = first_window path in
  match first with
  | Window_missing -> Ok None
  | Window_present { rows; rows_end; end_offset; _ } ->
    let* start = start_of_window first in
    Ok (Option.map (fun start -> { path; start; prefix = rows; rows_end; length = end_offset }) start)
;;

let scan_from reader ~from ~require_row ~init ~f =
  Private_jsonl_scan.fold_from_decoded reader.path ~prefix:reader.prefix ~require_row ~from
    ~rows_per_read:scan_window_rows ~decode:scanned ~init ~f
;;

let scan_back reader ~init ~f =
  Private_jsonl_scan.fold_back_decoded reader.path ~prefix:reader.prefix ~row_end:reader.rows_end
    ~rows_per_read:scan_window_rows ~decode:scanned ~init ~f
;;

let confirm_row reader ~at ~past ~matches =
  Private_jsonl_scan.confirm_row_end reader.path ~prefix:reader.prefix ~at ~past ~matches
  |> Result.map (fun (_ : int) -> ())
;;

(* The first window names both the log and its last complete byte.
   The tail walk validates that identity before consulting prior rows. *)
let identified path ~empty ~written =
  let ( let* ) = Result.bind in
  let* first = first_window path in
  let* tail, _ = read_tail_from path first in
  match tail with
  | Nothing_written -> Ok empty
  | Written { rows_end; _ } ->
    let* start = start_of_window first in
    (match start with
     | Some { id; _ } -> Ok (written id rows_end tail)
     | None -> Error Moved_while_reading)
;;

let read_for_request path =
  identified path ~empty:None ~written:(fun id offset (_ : tail) -> Some (id, offset))
;;

let read_for_append ~new_log_id path =
  identified path ~empty:(new_log_id, Nothing_written)
    ~written:(fun id (_ : int) tail -> id, tail)
;;

let row line = Yojson.Safe.to_string (Codec.to_json line) ^ "\n"

let append ~path ~at_end (first, rest) =
  let rows = List.map row (first :: rest) in
  let suffix = String.concat "" rows in
  let last_row_length = List.fold_left (fun (_ : int) row -> String.length row) 0 rows in
  let dir = Filename.dirname path in
  (* The offset-checked append does not create its directory. *)
  match Fs_compat.mkdir_p dir with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Error (Directory_unavailable { path = dir; detail = Printexc.to_string exn })
  | () ->
    (match
       Fs_compat.append_private_jsonl_durable_locked_at_end_offset_result path
         ~expected_end_offset:at_end suffix
     with
     (* The lines are on disk. A cleanup failure is about the descriptor, and
        calling it a write failure would invite a second append. *)
     | Fs_compat.Private_file_succeeded new_end
     | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = new_end; _ } ->
       Ok { new_end; last_at = new_end - last_row_length }
     | Fs_compat.Private_file_failed (Fs_compat.End_offset_mismatch { expected; actual })
     | Fs_compat.Private_file_failed_with_cleanup_failure
         { error = Fs_compat.End_offset_mismatch { expected; actual }; _ } ->
       Error (End_moved { expected; actual })
     (* The helper says this when the offset it was given is the file's
        length and the file ends in a fragment. The tail that was read ended
        at a line break, so the file is not the one that was read. *)
     | Fs_compat.Private_file_failed Fs_compat.Incomplete_jsonl_tail
     | Fs_compat.Private_file_failed_with_cleanup_failure
         { error = Fs_compat.Incomplete_jsonl_tail; _ } ->
       Error (End_moved { expected = at_end; actual = at_end })
     | Fs_compat.Private_file_failed
         (( Fs_compat.Incomplete_jsonl_tail_truncate_failed _
          | Fs_compat.Existing_jsonl_refused _
          | Fs_compat.Invalid_jsonl_suffix
          | Fs_compat.Negative_expected_end_offset _
          | Fs_compat.Durable_jsonl_append_failed _ ) as error)
     | Fs_compat.Private_file_failed_with_cleanup_failure
         { error =
             ( Fs_compat.Incomplete_jsonl_tail_truncate_failed _
             | Fs_compat.Existing_jsonl_refused _
             | Fs_compat.Invalid_jsonl_suffix
             | Fs_compat.Negative_expected_end_offset _
             | Fs_compat.Durable_jsonl_append_failed _ ) as error
         ; _
         } ->
       Error (Write_failed { path; detail = Fs_compat.private_jsonl_append_error_to_string error }))
;;
