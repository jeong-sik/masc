open Fs_compat_base_io
open Fs_compat_owned_file
open Fs_compat_jsonl_read
open Fs_compat_durable_append
open Fs_compat_private_jsonl_transaction
open Fs_compat_private_jsonl_write

module Private_jsonl_slice = struct
  type t =
    { bytes : string
    ; end_offset : int
    }

  type error =
    | Negative_offset of int
    | Missing_file_after_offset of int
    | Offset_beyond_end of
        { offset : int
        ; end_offset : int
        }
    | Offset_not_at_row_boundary of int
    | Incomplete_tail of int
    | Non_regular_file of Unix.file_kind
    | Io_failed of exn

  let error_to_string = function
    | Negative_offset offset -> Printf.sprintf "negative JSONL cursor: %d" offset
    | Missing_file_after_offset offset ->
      Printf.sprintf "JSONL store is missing after cursor %d" offset
    | Offset_beyond_end { offset; end_offset } ->
      Printf.sprintf "JSONL cursor %d is beyond end %d" offset end_offset
    | Offset_not_at_row_boundary offset ->
      Printf.sprintf "JSONL cursor %d is not a row boundary" offset
    | Incomplete_tail end_offset ->
      Printf.sprintf "JSONL store has an incomplete tail at end %d" end_offset
    | Non_regular_file kind ->
      "private JSONL store is not a regular file: " ^ file_kind_to_string kind
    | Io_failed exn -> Printexc.to_string exn
  ;;
end

let read_private_jsonl_slice_locked_with_io ~io path ~from =
  let open Private_jsonl_slice in
  if from < 0
  then Private_file_failed (Negative_offset from)
  else
    try
      test_exec_home_guard ~op:"read_private_jsonl_slice_locked" path;
      run_blocking_private_file_transaction
        ~label:"fs-compat-private-jsonl-read"
        ~path
        (fun () ->
           with_append_path_mutex path (fun () ->
             evict_inactive_cached_writer_for_path path;
             match Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC; Unix.O_NONBLOCK ] 0 with
             | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
               if from = 0
               then Private_file_succeeded { bytes = ""; end_offset = 0 }
               else Private_file_failed (Missing_file_after_offset from)
             | fd ->
               private_jsonl_with_fd_outcome
                 ~close_operation:Close_transaction_data
                 ~close_fd:io.close_fd
                 fd
                 (fun () ->
                    try
                      let kind = (Unix.fstat fd).Unix.st_kind in
                      if kind <> Unix.S_REG then Error (Non_regular_file kind)
                      else (
                      lock_whole_file_shared fd;
                      let end_offset = Unix.lseek fd 0 Unix.SEEK_END in
                      if from > end_offset
                      then Error (Offset_beyond_end { offset = from; end_offset })
                      else (
                        let byte_at offset =
                          (* See Unix.lseek: only the file-position side effect is required. *)
                          ignore (Unix.lseek fd offset Unix.SEEK_SET : int);
                          let byte = Bytes.create 1 in
                          let rec read () =
                            match Unix.read fd byte 0 1 with
                            | 1 -> Bytes.get byte 0
                            | 0 -> raise End_of_file
                            | count ->
                              invalid_arg
                                (Printf.sprintf
                                   "single-byte JSONL read returned %d bytes"
                                   count)
                            | exception Unix.Unix_error (Unix.EINTR, _, _) ->
                              read ()
                          in
                          read ()
                        in
                        if from > 0
                           && not (Char.equal (byte_at (from - 1)) '\n')
                        then Error (Offset_not_at_row_boundary from)
                        else if
                          end_offset > 0
                          && not (Char.equal (byte_at (end_offset - 1)) '\n')
                        then Error (Incomplete_tail end_offset)
                        else (
                          let length = end_offset - from in
                          (* See Unix.lseek: only the file-position side effect is required. *)
                          ignore (Unix.lseek fd from Unix.SEEK_SET : int);
                          let bytes = Bytes.create length in
                          let rec read_all offset =
                            if offset = length
                            then ()
                            else
                              match Unix.read fd bytes offset (length - offset) with
                              | 0 -> raise End_of_file
                              | count -> read_all (offset + count)
                              | exception Unix.Unix_error (Unix.EINTR, _, _) ->
                                read_all offset
                          in
                          read_all 0;
                          Ok
                            { bytes = Bytes.unsafe_to_string bytes
                            ; end_offset
                            })))
                    with
                    | Eio.Cancel.Cancelled _ as cancellation -> raise cancellation
                    | exn -> Error (Io_failed exn))))
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn -> Private_file_failed (Io_failed exn)
;;

let read_private_jsonl_slice_locked_result path ~from =
  read_private_jsonl_slice_locked_with_io
    ~io:private_jsonl_transaction_unix_io
    path
    ~from
;;

let read_private_jsonl_slice_locked_with_io_for_testing ~io path ~from =
  read_private_jsonl_slice_locked_with_io ~io path ~from
;;

module Private_jsonl_rows = struct
  type t =
    | Rows_missing
    | Rows_present of
        { rows : string
        ; rows_end : int
        ; end_offset : int
        }

  type error =
    | Non_regular_file of Unix.file_kind
    | Io_failed of exn

  let error_to_string = function
    | Non_regular_file kind ->
      "private JSONL store is not a regular file: " ^ file_kind_to_string kind
    | Io_failed exn -> Printexc.to_string exn
  ;;
end

(* The writer's framing rule applied by a reader: under the same per-path
   mutex and a shared cross-process lock, the file is every row that ends in
   '\n' plus, at most, one fragment a crashed append left behind (the
   exclusive lock means no append is in progress while the shared lock is
   held). The fragment is reported by [rows_end < end_offset], never returned
   as bytes, so the caller sees exactly the rows a later append would build
   on. *)
let read_private_jsonl_locked_with_errors
      ~io ~on_missing ~non_regular ~operation_failed path read =
  let capture operation f =
    private_jsonl_capture operation f |> Result.map_error operation_failed
  in
  try
    test_exec_home_guard ~op:"read_private_jsonl_rows_locked" path;
    run_blocking_private_file_transaction
      ~label:"fs-compat-private-jsonl-rows-read"
      ~path
      (fun () ->
         with_append_path_mutex path (fun () ->
           evict_inactive_cached_writer_for_path path;
           match capture Open_transaction_data (fun () ->
             match Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC; Unix.O_NONBLOCK ] 0 with
             | fd -> Some fd
             | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None) with
           | Error error -> Private_file_failed error
           | Ok None ->
             (match on_missing () with
              | Ok value -> Private_file_succeeded value
              | Error error -> Private_file_failed error)
           | Ok (Some fd) ->
             private_jsonl_with_fd_outcome
               ~close_operation:Close_transaction_data
               ~close_fd:io.close_fd
               fd
               (fun () ->
                  let open Result.Syntax in
                  let* stats = capture Inspect_transaction_data (fun () -> Unix.fstat fd) in
                  match stats.Unix.st_kind with
                    | (Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK
                      | Unix.S_FIFO | Unix.S_SOCK) as kind ->
                      Error (non_regular kind)
                    | Unix.S_REG ->
                      capture Read_transaction_data (fun () ->
                        lock_whole_file_shared fd;
                        read fd))))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exception_ ->
    Private_file_failed
      (operation_failed (private_jsonl_failure Read_transaction_data exception_))
;;

let read_private_jsonl_locked_with_io ~io ~missing path read =
  read_private_jsonl_locked_with_errors ~io ~on_missing:(fun () -> Ok missing)
    ~non_regular:(fun kind -> Private_jsonl_rows.Non_regular_file kind)
    ~operation_failed:(fun failure -> Private_jsonl_rows.Io_failed failure.exception_)
    path read
;;

let complete_rows bytes =
  let open Private_jsonl_rows in
  let end_offset = String.length bytes in
  let rows_end =
    match String.rindex_opt bytes '\n' with
    | Some newline -> newline + 1
    | None -> 0
  in
  Rows_present { rows = String.sub bytes 0 rows_end; rows_end; end_offset }
;;

let read_private_jsonl_rows_locked_with_io ~io path =
  read_private_jsonl_locked_with_io ~io ~missing:Private_jsonl_rows.Rows_missing path (fun fd ->
    complete_rows (read_fd_chunks fd))
;;

let read_private_jsonl_rows_locked_result path =
  read_private_jsonl_rows_locked_with_io ~io:private_jsonl_transaction_unix_io path
;;

let read_private_jsonl_rows_locked_with_io_for_testing ~io path =
  read_private_jsonl_rows_locked_with_io ~io path
;;

module Private_jsonl_fold = struct
  type 'a t =
    | Missing
    | Present of { value : 'a; rows_end : int; end_offset : int }

  type error =
    | Read_error of Private_jsonl_rows.error
    | Snapshot_changed
end

let fold_private_jsonl_fd ~snapshot_changed ~validate_binding fd ~init ~f =
  let open Private_jsonl_fold in
  let open Result.Syntax in
  let before = Unix.fstat fd in
  let* () = validate_binding before in
  let buffer = Bytes.create 65536 and row = Buffer.create 256 in
  let value = ref init and end_offset = ref 0 and rows_end = ref 0 in
  let rec read () =
    let remaining = before.Unix.st_size - !end_offset in
    let length = if remaining <= 0 then 0
      else Unix.read fd buffer 0 (min remaining (Bytes.length buffer)) in
    if length > 0 then (
      let start = ref 0 in
      for index = 0 to length - 1 do
        if Bytes.get buffer index = '\n' then (
          Buffer.add_subbytes row buffer !start (index - !start);
          value := f !value (Buffer.contents row);
          Buffer.clear row;
          rows_end := !end_offset + index + 1;
          start := index + 1)
      done;
      Buffer.add_subbytes row buffer !start (length - !start);
      end_offset := !end_offset + length;
      read ()) in
  read ();
  let* () = validate_binding before in
  if not (same_file_snapshot before (Unix.fstat fd))
      || !end_offset <> before.Unix.st_size
  then Error snapshot_changed
  else Ok (Present {value= !value;rows_end= !rows_end;end_offset= !end_offset})
;;

let private_jsonl_fold_outcome ~read_error = function
  | Private_file_succeeded (Ok value) -> Private_file_succeeded value
  | Private_file_succeeded (Error error) -> Private_file_failed error
  | Private_file_succeeded_with_cleanup_failure {value=Ok value;cleanup_failure} ->
    Private_file_succeeded_with_cleanup_failure {value;cleanup_failure}
  | Private_file_succeeded_with_cleanup_failure {value=Error error;cleanup_failure} ->
    Private_file_failed_with_cleanup_failure {error;cleanup_failure}
  | Private_file_failed error -> Private_file_failed (read_error error)
  | Private_file_failed_with_cleanup_failure {error;cleanup_failure} ->
    Private_file_failed_with_cleanup_failure {error=read_error error;cleanup_failure}
;;

let read_private_jsonl_rows_with_source_locked_result path =
  let open Private_jsonl_fold in
  read_private_jsonl_locked_with_io
    ~io:private_jsonl_transaction_unix_io
    ~missing:(Ok (Private_jsonl_rows.Rows_missing, None))
    path
    (fun fd ->
      let before = Unix.fstat fd in
      let bytes = read_fd_chunks fd in
      if String.length bytes <> before.Unix.st_size
         || not (same_file_snapshot before (Unix.fstat fd))
      then Error Snapshot_changed
      else
        match Unix.stat path with
        | current when same_file_snapshot before current ->
          Ok (complete_rows bytes, Some before)
        | _ -> Error Snapshot_changed
        | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Error Snapshot_changed)
  |> private_jsonl_fold_outcome ~read_error:(fun error -> Read_error error)
;;

let fold_private_jsonl_locked_result path ~init ~f =
  let open Private_jsonl_fold in
  read_private_jsonl_locked_with_io
    ~io:private_jsonl_transaction_unix_io ~missing:(Ok Missing) path (fun fd ->
      let validate_binding before =
        match Unix.stat path with
        | current ->
          if same_file_snapshot before current then Ok () else Error Snapshot_changed
        | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Error Snapshot_changed in
      fold_private_jsonl_fd ~snapshot_changed:Snapshot_changed ~validate_binding fd ~init ~f)
  |> private_jsonl_fold_outcome ~read_error:(fun error -> Read_error error)
;;

module Private_jsonl_unique_fold = struct
  type error =
    | Non_regular_file of Unix.file_kind
    | Snapshot_changed
    | Binding_refused of private_jsonl_transaction_error
    | Operation_failed of private_jsonl_operation_failure

  let error_to_string = function
    | Non_regular_file kind ->
      "private JSONL store is not a regular file: " ^ file_kind_to_string kind
    | Snapshot_changed -> "private JSONL source changed during observation"
    | Binding_refused error -> private_jsonl_transaction_error_to_string error
    | Operation_failed failure -> private_jsonl_operation_failure_to_string failure
end

let fold_private_jsonl_unique_regular_locked_with_io ~io path ~init ~f =
  let open Private_jsonl_unique_fold in
  let on_missing () =
    match Private_jsonl_absence.check path with
    | Ok () -> Ok (Ok Private_jsonl_fold.Missing)
    | Error (Private_jsonl_absence.Binding_refused error) ->
      Ok (Error (Binding_refused error))
    | Error (Private_jsonl_absence.Operation_failed failure) ->
      Error (Operation_failed failure)
  in
  read_private_jsonl_locked_with_errors ~io ~on_missing
    ~non_regular:(fun kind -> Non_regular_file kind)
    ~operation_failed:(fun failure -> Operation_failed failure)
    path (fun fd ->
      let validate_binding before =
        let open Result.Syntax in
        let* path_stats, fd_stats =
          private_jsonl_capture Inspect_transaction_path (fun () -> Unix.lstat path, Unix.fstat fd)
          |> Result.map_error (fun failure -> Operation_failed failure) in
        let* () = private_jsonl_validate_unique_regular_binding ~path ~path_stats ~fd_stats
          |> Result.map_error (fun error -> Binding_refused error) in
        if same_file_snapshot before path_stats && same_file_snapshot before fd_stats
        then Ok () else Error Snapshot_changed
      in
      fold_private_jsonl_fd ~snapshot_changed:Snapshot_changed ~validate_binding fd ~init ~f)
  |> private_jsonl_fold_outcome ~read_error:Fun.id
;;

let fold_private_jsonl_unique_regular_locked_result path ~init ~f =
  fold_private_jsonl_unique_regular_locked_with_io
    ~io:private_jsonl_transaction_unix_io path ~init ~f
;;

let fold_private_jsonl_unique_regular_locked_with_io_for_testing ~io path ~init ~f =
  fold_private_jsonl_unique_regular_locked_with_io ~io path ~init ~f
;;

module Private_jsonl_window = struct
  type previous_row_wanted =
    | No_previous_row
    | Nearest_accepted of (string -> bool)

  type t =
    | Window_missing
    | Window_present of
        { previous_row : (int * string) option
        ; from_starts_row : bool
        ; rows : string
        ; window_end : int
        ; rows_end : int
        ; end_offset : int
        }
end

(* A start line and an end probe usually need only a few bytes. Grow to
   the normal transfer size if a row or an incomplete tail crosses the
   first block. The block size never limits the length of either. *)
let window_probe_bytes = 4096

let window_rows fd ~from ~rows_end ~max_rows ~prefetched chunk =
  let rec take chunk length index rows =
    if rows >= max_rows || index >= length
    then index, rows
    else (
      match Bytes.index_from_opt chunk index '\n' with
      | Some newline when newline < length -> take chunk length (newline + 1) (rows + 1)
      | Some _ | None -> length, rows)
  in
  let read chunk offset rows =
    let length = Int.min (Bytes.length chunk) (rows_end - offset) in
    private_jsonl_read_at fd ~offset chunk ~length;
    take chunk length 0 rows
  in
  if from = rows_end then ""
  else (
    let first, used, rows =
      match prefetched with
      | Some start ->
        let index = from - start in
        let past, rows = take chunk (rows_end - start) index 0 in
        index, past - index, rows
      | None ->
        let used, rows = read chunk from 0 in
        0, used, rows
    in
    if rows = max_rows || from + used = rows_end
    then (
      if used = Bytes.length chunk
      then Bytes.unsafe_to_string chunk
      else Bytes.sub_string chunk first used)
    else (
      let buffer = Buffer.create (Int.min (rows_end - from) private_jsonl_read_chunk_bytes) in
      Buffer.add_subbytes buffer chunk first used;
      let chunk =
        if Bytes.length chunk = private_jsonl_read_chunk_bytes then chunk
        else Bytes.create (Int.min (rows_end - from - used) private_jsonl_read_chunk_bytes)
      in
      let rec forward offset rows =
        if rows >= max_rows || offset >= rows_end
        then Buffer.contents buffer
        else (
          let used, rows = read chunk offset rows in
          Buffer.add_subbytes buffer chunk 0 used;
          forward (offset + used) rows)
      in
      forward (from + used) rows))
;;

(* The nearest row before [row_end] that [wanted] accepts, as its start and its
   bytes without the '\n'. It walks back a row at a time, to the first row when
   none is accepted. The file is read a chunk at a time, and the rows a chunk
   holds are taken from it without reading them again. *)
let nearest_row_before fd ~row_end ~wanted =
  let chunk = Bytes.create (Int.min row_end private_jsonl_read_chunk_bytes) in
  let load ~until =
    let start = Int.max 0 (until - Bytes.length chunk) in
    private_jsonl_read_at fd ~offset:start chunk ~length:(until - start);
    start
  in
  (* [chunk] holds the file from [start] to [until]. The row at hand is what
     lies before [until] in the file, back to its start, and then [after]: its
     parts that lay in the chunks read before this one. *)
  let rec walk ~start ~until ~after =
    let row_start =
      match Bytes.rindex_from_opt chunk (until - start - 1) '\n' with
      | Some newline -> Some (start + newline + 1)
      | None -> if start = 0 then Some 0 else None
    in
    match row_start with
    | None ->
      let part = Bytes.sub_string chunk 0 (until - start) in
      walk ~start:(load ~until:start) ~until:start ~after:(part :: after)
    | Some row_start ->
      let part = Bytes.sub_string chunk (row_start - start) (until - row_start) in
      let row = String.concat "" (part :: after) in
      if wanted row
      then Some (row_start, row)
      else if row_start = 0
      then None
      else walk ~start ~until:(row_start - 1) ~after:[]
  in
  if row_end = 0
  then None
  else (
    let until = row_end - 1 in
    walk ~start:(load ~until) ~until ~after:[])
;;

(* The rows framing of [read_private_jsonl_rows_locked_with_io], under the same
   lock, for a reader that needs only some rows: where the complete rows end,
   the row before [from], and at most [max_rows] rows from [from]. The ends are
   found by scanning back a chunk at a time, so a read costs the rows it
   returns and the ones it looks at, not the whole store. *)
let window_reader ~from ~max_rows ~previous_row_wanted =
  if from < 0 then invalid_arg "read_private_jsonl_window_locked: negative offset";
  if max_rows < 1 then invalid_arg "read_private_jsonl_window_locked: max_rows below one";
  let open Private_jsonl_window in
  fun fd ->
    let end_offset = Unix.lseek fd 0 Unix.SEEK_END in
    let probe =
      match previous_row_wanted with
      | No_previous_row -> max_rows = 1 || end_offset - from <= window_probe_bytes
      | Nearest_accepted _ -> false
    in
    let size = if probe then window_probe_bytes else private_jsonl_read_chunk_bytes in
    let chunk = Bytes.create (Int.min end_offset size) in
    let newline_before = private_jsonl_newline_before fd ~chunk in
    let floor = end_offset - Bytes.length chunk in
    let rows_end =
      match newline_before ~until:end_offset ~floor with
      | Some newline -> newline + 1
      | None when floor = 0 -> 0
      | None ->
        let chunk =
          if probe then Bytes.create (Int.min floor private_jsonl_read_chunk_bytes) else chunk
        in
        (match private_jsonl_newline_before fd ~chunk ~until:floor ~floor:0 with
         | Some newline -> newline + 1
         | None -> 0)
    in
    let from_starts_row =
      from = 0 || from = rows_end
      || (from < rows_end
          && Char.equal
               (if from > floor then Bytes.get chunk (from - floor - 1)
                else private_jsonl_read_byte fd (Bytes.create 1) (from - 1))
               '\n')
    in
    if from > rows_end || not from_starts_row
    then
      Window_present
        { previous_row = None
        ; from_starts_row
        ; rows = ""
        ; window_end = from
        ; rows_end
        ; end_offset
        }
    else (
      let previous_row =
        match previous_row_wanted with
        | No_previous_row -> None
        | Nearest_accepted wanted -> nearest_row_before fd ~row_end:from ~wanted
      in
      (* A complete row at or beyond [floor] means the backward search
         stopped in its first block, so [chunk] still holds it. *)
      let prefetched = if from >= floor then Some floor else None in
      let rows = window_rows fd ~from ~rows_end ~max_rows ~prefetched chunk in
      Window_present
        { previous_row
        ; from_starts_row
        ; rows
        ; window_end = from + String.length rows
        ; rows_end
        ; end_offset
        })
;;

let read_private_jsonl_window_locked_result path ~from ~max_rows ~previous_row_wanted =
  read_private_jsonl_locked_with_io
    ~io:private_jsonl_transaction_unix_io
    ~missing:Private_jsonl_window.Window_missing
    path
    (window_reader ~from ~max_rows ~previous_row_wanted)
;;

let read_private_jsonl_window_if_prefix_locked_result
    ?(previous_row_wanted = Private_jsonl_window.No_previous_row) path ~prefix ~from ~max_rows =
  let read = window_reader ~from ~max_rows ~previous_row_wanted in
  read_private_jsonl_locked_with_io
    ~io:private_jsonl_transaction_unix_io
    ~missing:(Some Private_jsonl_window.Window_missing)
    path
    (fun fd ->
       let length = String.length prefix in
       if length = 0
       then Some (read fd)
       else if length > Unix.lseek fd 0 Unix.SEEK_END
       then None
       else (
         let actual = Bytes.create length in
         private_jsonl_read_at fd ~offset:0 actual ~length;
         if String.equal prefix (Bytes.unsafe_to_string actual) then Some (read fd) else None))
;;

(* A writer can lose both the append fsync and its rollback. A readable
   row alone is then insufficient evidence to publish a snapshot or to
   drop an unread bundle. Use the same locked descriptor throughout. *)
let confirm_private_jsonl_tail_locked ?validate_previous_row ~before_sync_file ~before_sync_parent path =
  let operation_failed (failure : private_jsonl_operation_failure) =
    Private_jsonl_rows.Io_failed failure.exception_
  in
  let on_missing () =
    match Private_jsonl_absence.check path with
    | Ok () -> Ok None
    | Error (Operation_failed failure) -> Error (operation_failed failure)
    | Error (Binding_refused error) ->
      Error (Private_jsonl_rows.Io_failed (Sys_error (private_jsonl_transaction_error_to_string error)))
  in
  read_private_jsonl_locked_with_errors ~io:private_jsonl_transaction_unix_io ~on_missing
    ~non_regular:(fun kind -> Private_jsonl_rows.Non_regular_file kind) ~operation_failed path
    (fun fd ->
       let before = Unix.fstat fd in
       let validate () =
         match private_jsonl_validate_open_binding ~operation:Inspect_transaction_path ~path fd with
         | Error error -> raise (Sys_error (private_jsonl_transaction_error_to_string error))
         | Ok () ->
           if not (same_file_snapshot before (Unix.fstat fd))
           then raise (Sys_error "private JSONL file changed during tail confirmation")
       in
       validate ();
       let chunk = Bytes.create private_jsonl_read_chunk_bytes in
       let newline ~until = private_jsonl_newline_before fd ~chunk ~until ~floor:0 in
       let row stop =
         let at = match newline ~until:stop with None -> 0 | Some prior -> prior + 1 in
         let length = stop - at in
         let bytes = Bytes.create length in
         private_jsonl_read_at fd ~offset:at bytes ~length;
         at, Bytes.unsafe_to_string bytes
       in
       match newline ~until:before.st_size with
       | None -> validate (); None
       | Some stop ->
         let at, bytes = row stop in
         Option.iter (fun check ->
           let previous = if at = 0 then None else Some (snd (row (at - 1))) in
           match check ~at previous with
           | Ok () -> ()
           | Error detail -> raise (Sys_error detail)) validate_previous_row;
         before_sync_file ();
         Unix.fsync fd;
         before_sync_parent ();
         fsync_parent_directory (Filename.dirname path);
         validate ();
         Some (at, bytes))
;;

let confirm_private_jsonl_tail_locked_result ?validate_previous_row path =
  confirm_private_jsonl_tail_locked ?validate_previous_row ~before_sync_file:ignore ~before_sync_parent:ignore path
;;

let confirm_private_jsonl_tail_locked_for_testing ~before_sync_file ~before_sync_parent path =
  confirm_private_jsonl_tail_locked ~before_sync_file ~before_sync_parent path
;;

module Private_jsonl_tail = struct
  type t =
    | Tail_missing
    | Tail_present of
        { rows : string
        ; prefix_omitted : bool
        ; incomplete_tail : bool
        ; end_offset : int
        }

  type error =
    | Invalid_max_bytes of int
    | Read_error of Private_jsonl_rows.error

  let error_to_string = function
    | Invalid_max_bytes bytes ->
      Printf.sprintf "private JSONL tail byte limit must be positive: %d" bytes
    | Read_error error -> Private_jsonl_rows.error_to_string error
  ;;
end

let read_private_jsonl_tail_locked_result
    ?(include_crossing_row=false) path ~max_bytes =
  let open Private_jsonl_tail in
  if max_bytes <= 0
  then Private_file_failed (Invalid_max_bytes max_bytes)
  else
    let read fd =
      let end_offset = Unix.lseek fd 0 Unix.SEEK_END in
      let from = max 0 (end_offset - max_bytes) in
      let from, starts_at_row =
        private_jsonl_tail_start fd ~include_crossing_row ~from
      in
      let length = end_offset - from in
      let bytes = Bytes.create length in
      private_jsonl_read_at fd ~offset:from bytes ~length;
      let bytes = Bytes.unsafe_to_string bytes in
      let rows_start =
        if starts_at_row then 0
        else match String.index_opt bytes '\n' with
          | Some newline -> newline + 1
          | None -> length
      in
      let rows_end =
        match String.rindex_opt bytes '\n' with
        | Some newline -> newline + 1
        | None -> 0
      in
      Tail_present
        { rows = String.sub bytes rows_start (max 0 (rows_end - rows_start))
        ; prefix_omitted = from > 0
        ; incomplete_tail = length > 0 && not (Char.equal bytes.[length - 1] '\n')
        ; end_offset
        }
    in
    match read_private_jsonl_locked_with_io ~io:private_jsonl_transaction_unix_io
            ~missing:Tail_missing path read with
    | Private_file_succeeded value -> Private_file_succeeded value
    | Private_file_succeeded_with_cleanup_failure { value; cleanup_failure } ->
      Private_file_succeeded_with_cleanup_failure { value; cleanup_failure }
    | Private_file_failed error -> Private_file_failed (Read_error error)
    | Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
      Private_file_failed_with_cleanup_failure { error = Read_error error; cleanup_failure }
;;
