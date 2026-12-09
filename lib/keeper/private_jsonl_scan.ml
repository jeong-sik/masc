type error =
  | Read_failed of
      { path : string
      ; detail : string
      }
  | Moved

let error_to_string = function
  | Read_failed { path; detail } -> Printf.sprintf "%s was not read: %s" path detail
  | Moved -> "the file was cut, replaced or removed while it was being read"
;;

let window path ~from ~rows_per_read =
  match
    Fs_compat.read_private_jsonl_window_locked_result path ~from ~max_rows:rows_per_read
      ~previous_row_wanted:No_previous_row
  with
  | Fs_compat.Private_file_failed error
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; _ } ->
    Error (Read_failed { path; detail = Fs_compat.Private_jsonl_rows.error_to_string error })
  | Fs_compat.Private_file_succeeded window
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = window; _ } -> Ok window
;;

type ('acc, 'stop) step =
  | Continue of 'acc
  | Stop of 'stop

type ('acc, 'stop) folded =
  | Reached_end of 'acc
  | Stopped of 'stop

type from_error =
  | Not_a_row_start of
      { from : int
      ; length : int
      }
  | Scan_failed of error

(* The rows of one window until [f] stops. [Continue] carries what the
   window leaves for the next one. *)
let rows_until_stop ~f acc ~from rows =
  let rec next acc start =
    match String.index_from_opt rows start '\n' with
    | None -> Continue acc
    | Some stop ->
      (match f acc ~at:(from + start) (String.sub rows start (stop - start)) with
       | Continue acc -> next acc (stop + 1)
       | Stop stopped -> Stop stopped)
  in
  next acc 0
;;

let fold_from path ~from ~rows_per_read ~init ~f =
  let rec through acc ~from ~rows ~window_end =
    if String.equal rows ""
    then Ok (Reached_end acc)
    else (
      match rows_until_stop ~f acc ~from rows with
      | Stop stopped -> Ok (Stopped stopped)
      | Continue acc ->
        (match window path ~from:window_end ~rows_per_read with
         | Error error -> Error (Scan_failed error)
         (* The row the last window ended at is gone. *)
         | Ok (Fs_compat.Private_jsonl_window.Window_missing | Window_present { from_starts_row = false; _ })
           -> Error (Scan_failed Moved)
         | Ok (Window_present { from_starts_row = true; rows; window_end = next_end; _ }) ->
           through acc ~from:window_end ~rows ~window_end:next_end))
  in
  match window path ~from ~rows_per_read with
  | Error error -> Error (Scan_failed error)
  | Ok Fs_compat.Private_jsonl_window.Window_missing ->
    if Int.equal from 0 then Ok (Reached_end init) else Error (Not_a_row_start { from; length = 0 })
  | Ok (Window_present { from_starts_row = false; end_offset; _ }) ->
    Error (Not_a_row_start { from; length = end_offset })
  | Ok (Window_present { from_starts_row = true; rows; window_end; _ }) ->
    through init ~from ~rows ~window_end
;;

(* A whole-file scan never stops early, so its stop value has no case. *)
type never = |

(* One loop reads every scan. A file that goes away after the first read is
   [Moved] here too, not a scan that ended. *)
let fold path ~rows_per_read ~init ~f =
  match
    fold_from path ~from:0 ~rows_per_read ~init ~f:(fun acc ~at row ->
      (Continue (f acc ~at row) : (_, never) step))
  with
  | Ok (Reached_end acc) -> Ok acc
  | Ok (Stopped _) -> .
  | Error (Scan_failed error) -> Error error
  (* Offset 0 starts a row in any file, so the first read saw the file
     change under it. *)
  | Error (Not_a_row_start { from = (_ : int); length = (_ : int) }) -> Error Moved
;;

(* Decoding rows (#57923). A chunk of rows up to [inline_chunk_bytes] decodes
   where the scan runs; a larger chunk decodes in one job of the CPU pool, so
   a fiber of the main domain waits for it instead of holding the domain.
   The first chunk is [inline_chunk_bytes] and each next one doubles, up to
   [max_chunk_bytes]: a reader that stops after a few rows decodes little
   more than it needed, and a long scan sends few jobs. *)
let inline_chunk_bytes = 16 * 1024
let max_chunk_bytes = 256 * 1024
let next_chunk_limit limit = Int.min max_chunk_bytes (limit * 2)

(* The first rows that fit in [limit] bytes, at least one, their bytes, and
   the rest. A row counts its line break. *)
let take_chunk ~limit rows =
  let rec take taken_rev bytes = function
    | [] -> List.rev taken_rev, bytes, []
    | (((_ : int), row) as next) :: rest as remaining ->
      let size = String.length row + 1 in
      if (not (List.is_empty taken_rev)) && bytes + size > limit
      then List.rev taken_rev, bytes, remaining
      else take (next :: taken_rev) (bytes + size) rest
  in
  take [] 0 rows
;;

let decode_chunk ~decode ~bytes chunk =
  let decode_all () = List.map (fun (key, row) -> decode key row) chunk in
  if bytes <= inline_chunk_bytes
  then decode_all ()
  else Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ decode_all
;;

let decode_rows ~decode rows =
  let rec chunks decoded_rev ~limit = function
    | [] -> List.concat (List.rev decoded_rev)
    | rows ->
      let chunk, bytes, rest = take_chunk ~limit rows in
      chunks (decode_chunk ~decode ~bytes chunk :: decoded_rev) ~limit:(next_chunk_limit limit) rest
  in
  chunks [] ~limit:inline_chunk_bytes rows
;;

(* [f] over decoded rows until it stops. *)
let rec fold_decoded_rows ~f acc = function
  | [] -> Continue acc
  | row :: rest ->
    (match f acc row with
     | Continue acc -> fold_decoded_rows ~f acc rest
     | Stop stopped -> Stop stopped)
;;

(* One window, a chunk at a time, until [f] stops. [Continue] carries the
   accumulator and the next chunk's limit to the next window. *)
let fold_window_decoded ~decode ~f (acc, limit) rows =
  let rec chunks acc ~limit = function
    | [] -> Continue (acc, limit)
    | rows ->
      let chunk, bytes, rest = take_chunk ~limit rows in
      (match fold_decoded_rows ~f acc (decode_chunk ~decode:(fun at row -> decode ~at row) ~bytes chunk) with
       | Continue acc -> chunks acc ~limit:(next_chunk_limit limit) rest
       | Stop stopped -> Stop stopped)
  in
  chunks acc ~limit rows
;;

(* The rows of one window, each with the offset it starts at, in file
   order. *)
let rows_of_window ~from rows =
  let rec collect rows_rev start =
    match String.index_from_opt rows start '\n' with
    | None -> List.rev rows_rev
    | Some stop ->
      collect ((from + start, String.sub rows start (stop - start)) :: rows_rev) (stop + 1)
  in
  collect [] 0
;;

let fold_from_decoded path ~from ~rows_per_read ~decode ~init ~f =
  let rec through state ~from ~rows ~window_end =
    if String.equal rows ""
    then Ok (Reached_end (fst state))
    else (
      match fold_window_decoded ~decode ~f state (rows_of_window ~from rows) with
      | Stop stopped -> Ok (Stopped stopped)
      | Continue state ->
        (match window path ~from:window_end ~rows_per_read with
         | Error error -> Error (Scan_failed error)
         (* The row the last window ended at is gone. *)
         | Ok (Fs_compat.Private_jsonl_window.Window_missing | Window_present { from_starts_row = false; _ })
           -> Error (Scan_failed Moved)
         | Ok (Window_present { from_starts_row = true; rows; window_end = next_end; _ }) ->
           through state ~from:window_end ~rows ~window_end:next_end))
  in
  match window path ~from ~rows_per_read with
  | Error error -> Error (Scan_failed error)
  | Ok Fs_compat.Private_jsonl_window.Window_missing ->
    if Int.equal from 0 then Ok (Reached_end init) else Error (Not_a_row_start { from; length = 0 })
  | Ok (Window_present { from_starts_row = false; end_offset; _ }) ->
    Error (Not_a_row_start { from; length = end_offset })
  | Ok (Window_present { from_starts_row = true; rows; window_end; _ }) ->
    through (init, inline_chunk_bytes) ~from ~rows ~window_end
;;

let fold_decoded path ~rows_per_read ~decode ~init ~f =
  match
    fold_from_decoded path ~from:0 ~rows_per_read ~decode ~init ~f:(fun acc row ->
      (Continue (f acc row) : (_, never) step))
  with
  | Ok (Reached_end acc) -> Ok acc
  | Ok (Stopped _) -> .
  | Error (Scan_failed error) -> Error error
  (* Offset 0 starts a row in any file, so the first read saw the file
     change under it. *)
  | Error (Not_a_row_start { from = (_ : int); length = (_ : int) }) -> Error Moved
;;
