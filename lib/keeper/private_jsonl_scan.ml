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

let window ?previous_row_wanted ~prefix path ~from ~rows_per_read =
  let failed error =
    Error (Read_failed { path; detail = Fs_compat.Private_jsonl_rows.error_to_string error })
  in
  let read : Fs_compat.Private_jsonl_window.t option -> _ = function
    | None -> Error Moved
    | Some Window_missing when Option.is_some prefix -> Error Moved
    | Some ((Window_present _ | Window_missing) as window) -> Ok window
  in
  (* The rows that were read are the answer either way. *)
  let not_settled failure =
    Log.Keeper.warn
      "rows read; descriptor settlement failed path=%s: %s"
      path
      (Fs_compat.private_jsonl_operation_failure_to_string failure)
  in
  match
    Fs_compat.read_private_jsonl_window_if_prefix_locked_result ?previous_row_wanted path
      ~prefix:(Option.value ~default:"" prefix) ~from ~max_rows:rows_per_read
  with
  | Fs_compat.Private_file_succeeded window -> read window
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = window; cleanup_failure } ->
    not_settled cleanup_failure;
    read window
  | Fs_compat.Private_file_failed error -> failed error
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
    not_settled cleanup_failure;
    failed error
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

let confirm_row_end path ~prefix ~at ~past ~matches =
  match window ~prefix:(Some prefix) path ~from:at ~rows_per_read:1 with
  | Error error -> Error error
  | Ok (Fs_compat.Private_jsonl_window.Window_present
          { from_starts_row = true; rows; window_end; rows_end; _ })
    when Int.equal window_end past
         && String.length rows > 0
         && matches (String.sub rows 0 (String.length rows - 1)) ->
    Ok rows_end
  | Ok (Window_missing | Window_present _) -> Error Moved
;;

(* A whole-file scan never stops early, so its stop value has no case. *)
type never = |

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

let fold_from_decoded ?prefix ?(require_row = false) path ~from ~rows_per_read ~decode ~init ~f =
  let rec through state ~from ~rows ~window_end ~rows_end =
    match fold_window_decoded ~decode ~f state (rows_of_window ~from rows) with
    | Stop stopped -> Ok (Stopped stopped)
    | Continue state when Int.equal window_end rows_end -> Ok (Reached_end (fst state))
    | Continue state ->
      (match window ~prefix path ~from:window_end ~rows_per_read with
       | Error error -> Error (Scan_failed error)
       (* The row the last window ended at is gone. *)
       | Ok (Fs_compat.Private_jsonl_window.Window_missing | Window_present { from_starts_row = false; _ })
         -> Error (Scan_failed Moved)
       | Ok (Window_present { from_starts_row = true; rows; window_end = next_end; rows_end; _ }) ->
         through state ~from:window_end ~rows ~window_end:next_end ~rows_end)
  in
  match window ~prefix path ~from ~rows_per_read with
  | Error error -> Error (Scan_failed error)
  | Ok Fs_compat.Private_jsonl_window.Window_missing ->
    if Int.equal from 0 && not require_row then Ok (Reached_end init)
    else Error (Not_a_row_start { from; length = 0 })
  | Ok (Window_present { rows = ""; end_offset; _ }) when require_row ->
    Error (Not_a_row_start { from; length = end_offset })
  | Ok (Window_present { from_starts_row = false; end_offset; _ }) ->
    Error (Not_a_row_start { from; length = end_offset })
  | Ok (Window_present { from_starts_row = true; rows; window_end; rows_end; _ }) ->
    through (init, inline_chunk_bytes) ~from ~rows ~window_end ~rows_end
;;

(* At most [rows_per_read] rows before [row_end] that end after [from], the
   last one first, each with the offset it starts at, and where the earliest of
   them starts. The
   window reader hands its predicate one row at a time and asks only whether
   to go on, so the rows are kept beside it. *)
let rows_before ~prefix path ~from ~row_end ~rows_per_read =
  let start = ref row_end and rows_rev = ref [] and taken = ref 0 in
  let enough row =
    start := !start - String.length row - 1;
    rows_rev := (!start, row) :: !rows_rev;
    incr taken;
    !start <= from || Int.equal !taken rows_per_read
  in
  match
    window ~previous_row_wanted:(Nearest_accepted enough) ~prefix:(Some prefix) path ~from:row_end
      ~rows_per_read:1
  with
  | Error error -> Error error
  | Ok (Fs_compat.Private_jsonl_window.Window_missing | Window_present { from_starts_row = false; _ })
    -> Error Moved
  | Ok (Window_present { from_starts_row = true; _ }) -> Ok (List.rev !rows_rev, !start)
;;

let fold_back_decoded ?(from = 0) path ~prefix ~row_end ~rows_per_read ~decode ~init ~f =
  let rec back state ~row_end =
    if row_end <= from
    then Ok (Reached_end (fst state))
    else (
      match rows_before ~prefix path ~from ~row_end ~rows_per_read with
      | Error error -> Error error
      | Ok (rows, start) ->
        (match fold_window_decoded ~decode ~f state rows with
         | Stop stopped -> Ok (Stopped stopped)
         | Continue state -> back state ~row_end:start))
  in
  back (init, inline_chunk_bytes) ~row_end
;;

let fold_back_from_end_decoded path ~rows_per_read ~decode ~init ~f =
  match window ~prefix:None path ~from:0 ~rows_per_read:1 with
  | Error error -> Error error
  | Ok Fs_compat.Private_jsonl_window.Window_missing -> Ok None
  | Ok (Window_present { rows = prefix; rows_end; _ }) ->
    fold_back_decoded path ~prefix ~row_end:rows_end ~rows_per_read ~decode ~init ~f
    |> Result.map Option.some
;;

(* One loop reads every scan. A file that goes away after the first read is
   [Moved] here too, not a scan that ended. *)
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
