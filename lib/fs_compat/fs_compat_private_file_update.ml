open Fs_compat_base_io
open Fs_compat_owned_file
open Fs_compat_path_ops
open Fs_compat_jsonl_read
open Fs_compat_durable_append
open Fs_compat_private_jsonl_transaction
open Fs_compat_private_jsonl_write

type 'a private_jsonl_recovery_validation =
  | Recovery_authorized
  | Recovery_refused of 'a

type 'a private_jsonl_recovered =
  | Recovered_prefix of string
  | Recovery_result of 'a

type private_file_locking = Wait_for_lock | Try_lock

type private_jsonl_rows_end =
  { device : int
  ; inode : int
  ; end_offset : int
  }

type private_jsonl_locked_file =
  { locked_device : int
  ; locked_inode : int
  ; locked_length : int
  ; read_locked : offset:int -> length:int -> string
  }

type 'kept private_jsonl_rows_read =
  | Rows_after_cursor of 'kept
  | Rows_from_start

type 'kept private_jsonl_rows_from_cursor =
  { read : 'kept private_jsonl_rows_read
  ; rows : string
  ; rows_end : private_jsonl_rows_end
  }

(* Where a suffix goes. A JSONL plan writes after the last row: bytes after
   the last newline are an append that stopped part way, never a row, and are
   cut first, as [append_private_jsonl_durable_locked_result] cuts them. *)
type suffix_start =
  | After_every_byte
  | After_last_row

(* Where a locked update starts reading, and the decision it hands the bytes
   to. One constructor per start, so a tail read cannot also name a cursor. *)
type 'a private_file_read_plan =
  | Read_whole_file of (string -> string option * 'a)
  | Read_tail_rows of
      { max_bytes : int
      ; include_crossing_row : bool
      ; decide : string -> string option * 'a
      }
  | Read_after_cursor :
      (private_jsonl_locked_file -> (private_jsonl_rows_end * 'kept) option)
      * ('kept private_jsonl_rows_from_cursor -> string option * 'a)
      -> 'a private_file_read_plan

let with_private_path_lock ~locking ~path f =
  match locking with
  | Wait_for_lock -> with_append_path_mutex path f
  | Try_lock ->
    (match try_with_append_path_mutex path f with
     | Some result -> result
     | None -> raise (Sys_error ("private file is busy: " ^ path)))

(* A writer's directory is made inside the blocking job that then writes the
   file, and nothing is remembered between calls: a directory that is there
   costs one [stat], and one that was removed is made again by the next
   write, whichever call removed it (#53279). *)
let make_directory_in_this_job dir =
  test_exec_home_guard ~op:"mkdir_p" dir;
  mkdir_p_unix dir
;;

(* As [make_directory_in_this_job], for the two transactions that made their
   directory with [mkdir_p] before their job: a directory whose making fails
   — including when a non-directory occupies the target directory's path or
   an ancestor, which [mkdir_p_unix] rejects with [Unix_error (ENOTDIR, ...)] —
   stays [Sys_error] in a fiber and outside one (#53324). *)
let make_transaction_directory_in_this_job dir =
  try make_directory_in_this_job dir with
  | Unix.Unix_error (code, operation, argument) ->
    raise
      (Sys_error
         (Stdlib.Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message code)))
;;

let update_private_file_durable_locked_with_io ?(create=true) ?(locking=Wait_for_lock) ?validate_prefix
    ?(confirm_existing=(fun () -> false)) ?(verify_content=false)
    ?(append_io=durable_append_unix_io) ~io path (plan : _ private_file_read_plan) =
  test_exec_home_guard ~op:"update_private_file_durable_locked" path;
  let dir = Filename.dirname path in
  run_blocking_private_file_transaction
    ~label:"fs-compat-durable-update"
    ~path
    (fun () ->
    if create then make_transaction_directory_in_this_job dir;
    with_private_path_lock ~locking ~path (fun () ->
      evict_inactive_cached_writer_for_path path;
      let require_binding = function
        | Ok () -> ()
        | Error (Private_jsonl_operation_failed failure) ->
          Printexc.raise_with_backtrace failure.exception_ failure.backtrace
        | Error ((Stable_lock_contended _ | Unexpected_stable_lock_permissions _
            | Invalid_stable_lock_state _ | Cursor_mismatch _
            | Unexpected_transaction_file_kind _ | Ambiguous_transaction_file_identity _
            | Transaction_path_binding_changed _
            | Transaction_content_changed _ | Incomplete_transaction_tail _
            | Invalid_transaction_suffix | Rewrite_stage_failed _
            | Rewrite_published_durability_unknown _ | Transaction_settlement_failed _
            | Transaction_append_failed _) as error) ->
          raise (Sys_error (private_jsonl_transaction_error_to_string error))
      in
      (* A pathname cannot authorize bytes read from a different opened inode.
         Keep the creating updater's setup/read exception contract, while
         sharing the existing-only updater's canonical binding validation. *)
      (match Unix.lstat path with
       | stats -> require_binding (private_jsonl_validate_unique_regular_binding
           ~path ~path_stats:stats ~fd_stats:stats)
       | exception Unix.Unix_error (Unix.ENOENT, _, _) when create -> ());
      let fd =
        Unix.openfile path
          ([ Unix.O_RDWR; Unix.O_APPEND; Unix.O_CLOEXEC; Unix.O_NONBLOCK ] @ if create then [Unix.O_CREAT] else [])
          0o600
      in
      private_jsonl_with_fd_outcome
        ~close_operation:Close_transaction_data
        ~close_fd:io.close_fd
        fd
        (fun () ->
           let validate_binding () = require_binding
             (private_jsonl_validate_open_binding ~operation:Inspect_transaction_path ~path fd) in
           validate_binding ();
           let sync_parent () = io.before_sync_parent dir; fsync_parent_directory dir in
           (match locking with Wait_for_lock -> sync_parent () | Try_lock -> ());
           (* See Unix.lseek: only the file-position side effect is required. *)
           ignore (Unix.lseek fd 0 Unix.SEEK_SET : int);
           (match locking with
            | Wait_for_lock -> lock_whole_file fd
            | Try_lock ->
              if not (try_lock_whole_file fd) then
                raise (Sys_error ("private file is busy: " ^ path)));
           validate_binding ();
           (* Even setting the same mode can change ctime and invalidate the
              current lock holder's snapshot. Change it only under our lock. *)
           Unix.fchmod fd 0o600;
           (* A try-lock caller must be able to reject contention before the
              parent fsync, while still syncing before touching payload bytes. *)
           (match locking with Try_lock -> sync_parent () | Wait_for_lock -> ());
           (* See Unix.lseek: only the file-position side effect is required. *)
           ignore (Unix.lseek fd 0 Unix.SEEK_SET : int);
           let before_read = Unix.fstat fd in
           (* A row starts at the first byte of the file and after each
              newline. *)
           let row_starts_at offset =
             offset = 0
             || Char.equal (private_jsonl_read_byte fd (Bytes.create 1) (offset - 1)) '\n'
           in
           (* Where the read starts, whether that byte starts a row, and the
              decision over the bytes read from there. *)
           let from, starts_at_row, suffix_start, decide =
             match plan with
             | Read_whole_file decide -> 0, true, After_every_byte, decide
             | Read_tail_rows { max_bytes; include_crossing_row; decide } ->
               let from = Int.max 0 (before_read.Unix.st_size - max_bytes) in
               let from, starts_at_row =
                 private_jsonl_tail_start fd ~include_crossing_row ~from
               in
               from, starts_at_row, After_every_byte, decide
             | Read_after_cursor (after, decide) ->
               (* The caller names its end here, under the lock, so an end
                  that another holder of the lock moved since the caller last
                  looked is the end it gets. Its reads of the bytes before
                  that end end with [after]: the descriptor is closed later. *)
               let locked_reads_open = ref true in
               let read_locked ~offset ~length =
                 if not !locked_reads_open
                 then invalid_arg "private JSONL locked read after its update chose a start";
                 if offset < 0 || length < 0 || offset > before_read.Unix.st_size - length
                 then invalid_arg "private JSONL locked read outside the locked file";
                 let buffer = Bytes.create length in
                 private_jsonl_read_at fd ~offset buffer ~length;
                 Bytes.unsafe_to_string buffer
               in
               let chosen =
                 Fun.protect
                   ~finally:(fun () -> locked_reads_open := false)
                   (fun () ->
                      after
                        { locked_device = before_read.Unix.st_dev
                        ; locked_inode = before_read.Unix.st_ino
                        ; locked_length = before_read.Unix.st_size
                        ; read_locked
                        })
               in
               (* An end of another file, one past this file's end, or one
                  where no row of this file starts is not the end of rows read
                  from it: the read starts at the first byte, and what the
                  caller kept with that end is not handed back. *)
               let read, from =
                 match chosen with
                 | None -> Rows_from_start, 0
                 | Some ({ device; inode; end_offset }, kept) ->
                   if Int.equal device before_read.Unix.st_dev
                      && Int.equal inode before_read.Unix.st_ino
                      && end_offset >= 0
                      && end_offset <= before_read.Unix.st_size
                      && row_starts_at end_offset
                   then Rows_after_cursor kept, end_offset
                   else Rows_from_start, 0
               in
               ( from
               , true
               , After_last_row
               , fun existing ->
                   let rows_length = private_jsonl_last_complete_row_length existing in
                   let rows =
                     if rows_length = String.length existing
                     then existing
                     else String.sub existing 0 rows_length
                   in
                   decide
                     { read
                     ; rows
                     ; rows_end =
                         { device = before_read.Unix.st_dev
                         ; inode = before_read.Unix.st_ino
                         ; end_offset = from + rows_length
                         }
                     } )
           in
           ignore (Unix.lseek fd from Unix.SEEK_SET : int);
           let existing = read_fd_chunks fd in
           let same_snapshot left right =
             left.Unix.st_dev=right.Unix.st_dev && left.st_ino=right.st_ino
             && left.st_size=right.st_size && left.st_mtime=right.st_mtime
             && left.st_ctime=right.st_ctime in
           let require_snapshot expected =
             validate_binding ();
             if verify_content && not (same_snapshot expected (Unix.fstat fd)) then
               raise (Sys_error "private file changed during reconciliation") in
           require_snapshot before_read;
           let verify_bytes expected =
             validate_binding ();
             let before = Unix.fstat fd in
             ignore (Unix.lseek fd 0 Unix.SEEK_SET : int);
             let actual = read_fd_chunks fd in
             if not (String.equal expected actual) then
               raise (Sys_error "private file contents changed during reconciliation");
             require_snapshot before in
           let existing =
             if starts_at_row then existing
             else match String.index_opt existing '\n' with
             | None -> existing
             | Some newline ->
               String.sub existing (newline + 1) (String.length existing - newline - 1)
           in
           let recovered = match validate_prefix with
             | None -> Ok (Recovered_prefix existing)
             | Some validate_prefix ->
               let complete_length = private_jsonl_last_complete_row_length existing in
               let prefix = if complete_length = String.length existing then existing
                 else String.sub existing 0 complete_length in
               let validation = validate_prefix prefix in
               validate_binding ();
               (match validation with
                | Recovery_refused result -> Ok (Recovery_result result)
                | Recovery_authorized ->
                  if complete_length = String.length existing then Ok (Recovered_prefix prefix)
                  else
                    let open Result.Syntax in
                    let failure append_failure = {append_failure; rollback_failures=[]} in
                    let* () = run_unix_io ~operation:Incomplete_tail_truncate (fun () ->
                      Unix.ftruncate fd complete_length) |> Result.map_error failure in
                    let* () = run_unix_io ~operation:Incomplete_tail_fsync (fun () -> Unix.fsync fd)
                      |> Result.map_error failure in
                    Ok (Recovered_prefix prefix)) in
           Result.bind recovered (function
           | Recovery_result result -> validate_binding (); Ok result
           | Recovered_prefix existing ->
           if Option.is_some validate_prefix then validate_binding ();
           let suffix, result = decide existing in
           validate_binding ();
           if verify_content then (require_snapshot before_read; verify_bytes existing);
           match suffix with
            | None ->
              if not (confirm_existing ()) then Ok result else
              run_unix_io ~operation:Append_fsync (fun () -> append_io.fsync fd)
              |> Result.map_error (fun append_failure -> {append_failure;rollback_failures=[]})
              |> Result.map (fun () ->
                validate_binding ();
                if verify_content then (require_snapshot before_read; verify_bytes existing);
                result)
            | Some suffix ->
              (* See Unix.lseek: only the file-position side effect is required. *)
              let file_length = Unix.lseek fd 0 Unix.SEEK_END in
              let append_from =
                match suffix_start with
                | After_every_byte -> Ok file_length
                | After_last_row ->
                  let rows_end = from + private_jsonl_last_complete_row_length existing in
                  if rows_end = file_length
                  then Ok rows_end
                  else
                    let open Result.Syntax in
                    let failure append_failure = { append_failure; rollback_failures = [] } in
                    let* () =
                      run_unix_io ~operation:Incomplete_tail_truncate (fun () ->
                        Unix.ftruncate fd rows_end)
                      |> Result.map_error failure
                    in
                    let* () =
                      run_unix_io ~operation:Incomplete_tail_fsync (fun () -> Unix.fsync fd)
                      |> Result.map_error failure
                    in
                    Stdlib.Printf.eprintf
                      "[fs_compat] WARN: cut an incomplete JSONL tail path=%s cut_bytes=%d kept_bytes=%d\n%!"
                      path
                      (file_length - rows_end)
                      rows_end;
                    Ok rows_end
              in
              Result.bind append_from (fun original_length ->
                append_fd_durable
                  ~io:append_io
                  ~fd
                  ~original_length
                  suffix
                |> Result.map (fun () ->
                  validate_binding ();
                  if verify_content then verify_bytes (existing ^ suffix);
                  result))))))
;;

type 'a private_file_decision =
  | Refuse_update of 'a
  | Confirm_existing of 'a
  | Append_confirmed of string * 'a

let reconcile_private_file_durable_locked_with_append_io ~locking ~append_io path decide =
  let confirmation = ref false in
  update_private_file_durable_locked_with_io ~locking
    ~verify_content:true ~confirm_existing:(fun () -> !confirmation) ~append_io
    ~io:private_jsonl_transaction_unix_io path (Read_whole_file (fun existing ->
      match decide existing with
      | Refuse_update result -> None,result
      | Confirm_existing result -> confirmation := true; None,result
      | Append_confirmed (suffix,result) -> Some suffix,result))
;;

let reconcile_private_file_durable_locked_with_append_io_for_testing ~append_io path decide =
  reconcile_private_file_durable_locked_with_append_io ~locking:Wait_for_lock ~append_io path decide
;;

let reconcile_private_file_durable_locked_result ?(locking=Wait_for_lock) path decide =
  reconcile_private_file_durable_locked_with_append_io ~locking
    ~append_io:durable_append_unix_io path decide
;;

let update_private_file_durable_locked_result path decide =
  update_private_file_durable_locked_with_io
    ~io:private_jsonl_transaction_unix_io
    path
    (Read_whole_file decide)
;;

let update_private_jsonl_after_cursor_durable_locked_result ?(create=true) path ~after decide =
  update_private_file_durable_locked_with_io ~create
    ~io:private_jsonl_transaction_unix_io
    path
    (Read_after_cursor (after, decide))
;;

let update_private_file_tail_durable_locked_result
    ?(include_crossing_row=false) path ~max_bytes decide =
  if max_bytes <= 0 then invalid_arg "update_private_file_tail_durable_locked_result";
  update_private_file_durable_locked_with_io
    ~io:private_jsonl_transaction_unix_io path
    (Read_tail_rows { max_bytes; include_crossing_row; decide })
;;

let update_private_file_tail_durable_locked_with_append_io_for_testing
    ~append_io path ~max_bytes decide =
  if max_bytes <= 0 then invalid_arg "update_private_file_tail_durable_locked_result";
  update_private_file_durable_locked_with_io ~append_io
    ~io:private_jsonl_transaction_unix_io path
    (Read_tail_rows { max_bytes; include_crossing_row = false; decide })
;;

let recover_and_update_private_jsonl_durable_locked_result ?(create=true) ?(locking=Wait_for_lock) ~validate_prefix path decide =
  update_private_file_durable_locked_with_io ~create ~locking ~validate_prefix
    ~io:private_jsonl_transaction_unix_io path (Read_whole_file decide)
;;

let update_private_file_durable_locked_with_io_for_testing ?(create=true) ~io path decide =
  update_private_file_durable_locked_with_io ~create ~io path (Read_whole_file decide)
;;

let update_existing_private_file_durable_locked_with_io ~io path decide =
  test_exec_home_guard ~op:"update_existing_private_file_durable_locked" path;
  run_blocking_private_file_transaction
    ~label:"fs-compat-existing-durable-update"
    ~path
    (fun () ->
       with_append_path_mutex path (fun () ->
         evict_inactive_cached_writer_for_path path;
         (* Reject special files before opening them; O_NONBLOCK also prevents a
            raced FIFO substitution from blocking before descriptor validation. *)
         let inspected =
           match Unix.lstat path with
           | stats ->
             if stats.Unix.st_kind <> Unix.S_REG
             then Error (Unexpected_transaction_file_kind stats.Unix.st_kind)
             else Ok (Some stats)
           | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
           | exception (Eio.Cancel.Cancelled _ as cancellation) -> raise cancellation
           | exception exception_ ->
             Error
               (Private_jsonl_operation_failed
                  (private_jsonl_failure Inspect_transaction_path exception_))
         in
         match inspected with
         | Error error -> Private_file_failed error
         | Ok None -> Private_file_succeeded None
         | Ok (Some _) ->
           match
             private_jsonl_open_existing ~close_fd:io.close_fd path
               [ Unix.O_RDWR; Unix.O_APPEND ]
           with
           | Error error -> Private_file_failed error
           | Ok None -> Private_file_succeeded None
           | Ok (Some fd) ->
             private_jsonl_with_fd_outcome
               ~close_operation:Close_transaction_data
               ~close_fd:io.close_fd fd
               (fun () ->
                  let open Result.Syntax in
                  let* () =
                    private_jsonl_capture Read_transaction_data (fun () ->
                      ignore (Unix.lseek fd 0 Unix.SEEK_SET : int);
                      lock_whole_file fd)
                    |> Result.map_error (fun failure ->
                      Private_jsonl_operation_failed failure)
                  in
                  let* () =
                    private_jsonl_validate_open_binding
                      ~operation:Inspect_transaction_path ~path fd
                  in
                  let* existing =
                    private_jsonl_capture Read_transaction_data (fun () ->
                      ignore (Unix.lseek fd 0 Unix.SEEK_SET : int);
                      read_fd_chunks fd)
                    |> Result.map_error (fun failure ->
                      Private_jsonl_operation_failed failure)
                  in
                  let suffix, result = decide existing in
                  match suffix with
                  | None -> Ok (Some result)
                  | Some suffix ->
                    let* original_length =
                      private_jsonl_capture Read_transaction_data (fun () ->
                        Unix.lseek fd 0 Unix.SEEK_END)
                      |> Result.map_error (fun failure ->
                        Private_jsonl_operation_failed failure)
                    in
                    append_fd_durable ~io:durable_append_unix_io
                      ~fd ~original_length suffix
                    |> Result.map_error (fun error -> Transaction_append_failed error)
                    |> Result.map (fun () -> Some result))))
;;

let update_existing_private_file_durable_locked_result path decide =
  update_existing_private_file_durable_locked_with_io
    ~io:private_jsonl_transaction_unix_io path decide
;;

let update_existing_private_file_durable_locked_with_io_for_testing ~io path decide =
  update_existing_private_file_durable_locked_with_io ~io path decide
;;

let rewrite_private_file_durable_locked_result ?(strict = false) path decide =
  let save = if strict then save_file_atomic_strict else save_file_atomic in
  test_exec_home_guard ~op:"rewrite_private_file_durable_locked" path;
  let dir = Filename.dirname path in
  run_blocking_private_file_transaction
    ~label:"fs-compat-durable-rewrite"
    ~path
    (fun () ->
    make_transaction_directory_in_this_job dir;
    with_append_path_mutex path (fun () ->
      evict_inactive_cached_writer_for_path path;
      let existing = Option.value (load_file_opt path) ~default:"" in
      let content, result = decide existing in
      match content with
      | None -> Ok result
      | Some content ->
        (match save path content with
         | Ok () -> Ok result
         | Error message -> Error message)))
;;

type private_jsonl_append_error =
  | Incomplete_jsonl_tail
  | Incomplete_jsonl_tail_truncate_failed of durable_append_failure
  | Existing_jsonl_refused of string
  | Invalid_jsonl_suffix
  | Negative_expected_end_offset of int
  | End_offset_mismatch of
      { expected : int
      ; actual : int
      }
  | Durable_jsonl_append_failed of durable_append_error

let private_jsonl_append_error_to_string = function
  | Incomplete_jsonl_tail ->
    "existing JSONL file ends with an incomplete row"
  | Incomplete_jsonl_tail_truncate_failed failure ->
    Printf.sprintf
      "existing JSONL file ends with an incomplete row that could not be cut: %s"
      (durable_append_failure_to_string failure)
  | Existing_jsonl_refused detail -> "existing JSONL refused: " ^ detail
  | Invalid_jsonl_suffix ->
    "JSONL append suffix must be non-empty and newline-terminated"
  | Negative_expected_end_offset offset ->
    Printf.sprintf "expected JSONL end offset must be non-negative: %d" offset
  | End_offset_mismatch { expected; actual } ->
    Printf.sprintf
      "JSONL end offset mismatch: expected %d, observed %d"
      expected
      actual
  | Durable_jsonl_append_failed error -> durable_append_error_to_string error
;;

(* A final fragment with no '\n' is what an append leaves when the process
   dies part way through it, so it is never a row. The rows end right after
   the last '\n'. Called under the append lock. *)
let last_newline fd until =
  let chunk = Bytes.create (Int.min until private_jsonl_read_chunk_bytes) in
  private_jsonl_newline_before fd ~chunk ~until ~floor:0
;;

let read_jsonl_rows_end fd length =
  match last_newline fd length with
  | None -> Ok 0
  | Some newline -> Ok (newline + 1)
  | exception Unix.Unix_error (error, function_name, argument) ->
    Error (unix_failure ~operation:Incomplete_tail_read error function_name argument)
;;

(* The caller holds the append lock and has checked that [past] is
   a complete boundary. Only materialize the previous row on demand. *)
let last_complete_row fd past =
  if past = 0 then None
  else
    let until = past - 1 in
    let offset = match last_newline fd until with None -> 0 | Some newline -> newline + 1 in
    let length = until - offset in
    let bytes = Bytes.create length in
    private_jsonl_read_at fd ~offset bytes ~length;
    Some (Bytes.unsafe_to_string bytes)
;;

(* The caller holds the path mutex, which the other appenders here also take
   ([append_lines], [append_jsonl], [update_private_file_durable_locked_result]),
   and the exclusive [lockf], which every durable writer in another process
   takes. No such writer is in the file while it is cut back to [rows_end] and
   fsynced; a writer in another process that takes neither lock is not
   excluded. Returns the length the append then starts from. *)
let cut_incomplete_jsonl_tail ~path ~fd ~end_offset ~rows_end =
  Result.bind
    (run_unix_io ~operation:Incomplete_tail_truncate (fun () ->
       Unix.ftruncate fd rows_end))
    (fun () ->
       Result.map
         (fun () ->
            Stdlib.Printf.eprintf
              "[fs_compat] WARN: cut an incomplete JSONL tail path=%s cut_bytes=%d kept_bytes=%d\n%!"
              path
              (end_offset - rows_end)
              rows_end;
            rows_end)
         (run_unix_io ~operation:Incomplete_tail_fsync (fun () -> Unix.fsync fd)))
;;

(* Called under the append lock; stops after the first row without loading the
   journal. A file with only an incomplete first row is presented as-is. *)
let read_first_jsonl_row fd =
  ignore (Unix.lseek fd 0 Unix.SEEK_SET : int);
  let row = Buffer.create 256 in
  let chunk = Bytes.create 4096 in
  let rec loop () =
    match Unix.read fd chunk 0 (Bytes.length chunk) with
    | 0 -> Buffer.contents row
    | count ->
        (match Bytes.index_opt (Bytes.sub chunk 0 count) '\n' with
         | Some newline -> Buffer.add_subbytes row chunk 0 newline; Buffer.contents row
         | None -> Buffer.add_subbytes row chunk 0 count; loop ())
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> loop () in
  loop ()
;;

let append_private_jsonl_durable_locked_with_expected_end_offset_with_io
      ?validate_first_row
      ?validate_last_row
      ~io
      path
      ~expected_end_offset
      suffix
  =
  if String.equal suffix ""
     || not (Char.equal suffix.[String.length suffix - 1] '\n')
  then Private_file_failed Invalid_jsonl_suffix
  else
    match expected_end_offset with
    | Some offset when offset < 0 ->
      Private_file_failed (Negative_expected_end_offset offset)
    | _ ->
      run_blocking_private_file_transaction
        ~label:"fs-compat-durable-append"
        ~path
        (fun () ->
           test_exec_home_guard ~op:"append_private_jsonl_durable_locked" path;
           let dir = Filename.dirname path in
           make_directory_in_this_job dir;
           with_append_path_mutex path (fun () ->
             evict_inactive_cached_writer_for_path path;
             match
               (match Unix.lstat path with
                | stats when stats.Unix.st_kind <> Unix.S_REG ->
                  Error
                    (Existing_jsonl_refused
                       ("private JSONL store is not a regular file: "
                        ^ file_kind_to_string stats.Unix.st_kind))
                | stats when stats.Unix.st_nlink <> 1 ->
                  Error
                    (Existing_jsonl_refused
                       (Printf.sprintf
                          "private JSONL store has ambiguous hard-link identity: %s (links=%d)"
                          path
                          stats.Unix.st_nlink))
                | _ -> Ok ()
                | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
                  (match expected_end_offset with
                   | Some expected when expected > 0 ->
                     Error (End_offset_mismatch { expected; actual = 0 })
                   | Some _ | None -> Ok ()))
             with
             | Error error -> Private_file_failed error
             | Ok () ->
             let fd =
               Unix.openfile path
                 [ Unix.O_RDWR; Unix.O_CREAT; Unix.O_APPEND; Unix.O_CLOEXEC; Unix.O_NONBLOCK ]
                 0o600
             in
             private_jsonl_with_fd_outcome
               ~close_operation:Close_transaction_data
               ~close_fd:io.close_fd
               fd
               (fun () ->
                  let validate_binding () =
                    match Unix.lstat path, Unix.fstat fd with
                    | path_stats, _ when path_stats.Unix.st_kind <> Unix.S_REG ->
                      Error
                        (Existing_jsonl_refused
                           ("private JSONL store is not a regular file: "
                            ^ file_kind_to_string path_stats.Unix.st_kind))
                    | _, fd_stats when fd_stats.Unix.st_kind <> Unix.S_REG ->
                      Error
                        (Existing_jsonl_refused
                           ("private JSONL store is not a regular file: "
                            ^ file_kind_to_string fd_stats.Unix.st_kind))
                    | path_stats, _ when path_stats.Unix.st_nlink <> 1 ->
                      Error
                        (Existing_jsonl_refused
                           (Printf.sprintf
                              "private JSONL store has ambiguous hard-link identity: %s (links=%d)"
                              path
                              path_stats.Unix.st_nlink))
                    | _, fd_stats when fd_stats.Unix.st_nlink <> 1 ->
                      Error
                        (Existing_jsonl_refused
                           (Printf.sprintf
                              "private JSONL store has ambiguous hard-link identity: %s (links=%d)"
                              path
                              fd_stats.Unix.st_nlink))
                    | path_stats, fd_stats
                      when not (private_jsonl_same_identity path_stats fd_stats) ->
                      Error
                        (Existing_jsonl_refused
                           ("private JSONL store path binding changed during operation: "
                            ^ path))
                    | _ -> Ok ()
                  in
                  let validation =
                    Result.bind (validate_binding ()) (fun () ->
                      io.before_sync_parent dir;
                      fsync_parent_directory dir;
                      (* See Unix.lseek: only the file-position side effect is required. *)
                      ignore (Unix.lseek fd 0 Unix.SEEK_SET : int);
                      lock_whole_file fd;
                      Result.bind (validate_binding ()) (fun () ->
                        (* A waiting append must not change the lock holder's ctime. *)
                        Unix.fchmod fd 0o600;
                        let original_length = Unix.lseek fd 0 Unix.SEEK_END in
                        match validate_first_row with
                        | None -> Ok original_length
                        | Some _ when original_length = 0 -> Ok original_length
                        | Some validate ->
                          validate (read_first_jsonl_row fd)
                          |> Result.map (fun () -> original_length)
                          |> Result.map_error (fun detail -> Existing_jsonl_refused detail)))
                  in
                  Result.bind validation (fun original_length ->
                    let tail_is_complete =
                      if original_length = 0
                      then true
                      else (
                        (* See Unix.lseek: only the file-position side effect is required. *)
                        ignore (Unix.lseek fd (original_length - 1) Unix.SEEK_SET : int);
                        let byte = Bytes.create 1 in
                        let rec read_tail () =
                          match Unix.read fd byte 0 1 with
                          | 1 -> Char.equal (Bytes.get byte 0) '\n'
                          | 0 -> false
                          | _ -> false
                          | exception Unix.Unix_error (Unix.EINTR, _, _) -> read_tail ()
                        in
                        read_tail ())
                    in
                    (* An offset names where the rows the caller read end. A
                       fragment after the last '\n' was never a row, so a
                       caller that stopped at that '\n' read every row there
                       is and its append cuts the fragment, as the append
                       without an offset does. A caller that counted the
                       fragment in its offset read something that is not a
                       row, and is refused with the file left as it is. *)
                    let authorize rows_end =
                      if rows_end > Int.max_int - String.length suffix then
                        Error (Existing_jsonl_refused "append would overflow the JSONL byte offset")
                      else
                        match validate_last_row with
                        | None -> Ok rows_end
                        | Some check ->
                          check (last_complete_row fd rows_end)
                          |> Result.map_error (fun detail -> Existing_jsonl_refused detail)
                          |> Result.map (fun () -> rows_end)
                    in
                    let append_from =
                      let truncate_failed failure =
                        Incomplete_jsonl_tail_truncate_failed failure
                      in
                      match tail_is_complete, expected_end_offset with
                      | true, Some expected when expected <> original_length ->
                        Error
                          (End_offset_mismatch
                             { expected; actual = original_length })
                      | true, (Some _ | None) -> authorize original_length
                      | false, Some expected when expected = original_length ->
                        Error Incomplete_jsonl_tail
                      | false, (Some _ | None) ->
                        Result.bind
                          (read_jsonl_rows_end fd original_length
                           |> Result.map_error truncate_failed)
                          (fun rows_end ->
                             match expected_end_offset with
                             | Some expected when expected <> rows_end ->
                               Error
                                 (End_offset_mismatch
                                    { expected; actual = original_length })
                             | Some _ | None ->
                               Result.bind (authorize rows_end) (fun rows_end ->
                                 cut_incomplete_jsonl_tail ~path ~fd ~end_offset:original_length ~rows_end
                                 |> Result.map_error truncate_failed))
                    in
                    (match append_from with
                     | Error _ as error -> error
                     | Ok append_from ->
                       (* See Unix.lseek: only the file-position side effect is required. *)
                       ignore (Unix.lseek fd 0 Unix.SEEK_END : int);
                       append_fd_durable
                         ~io:durable_append_unix_io
                         ~fd
                         ~original_length:append_from
                         suffix
                       |> Result.map_error (fun error ->
                         Durable_jsonl_append_failed error)
                       |> Result.map (fun () ->
                         append_from + String.length suffix))))))
;;

let append_private_jsonl_durable_locked_with_expected_end_offset_result
      ?validate_last_row
      path
      ~expected_end_offset
      suffix
  =
  append_private_jsonl_durable_locked_with_expected_end_offset_with_io
    ?validate_last_row ~io:private_jsonl_transaction_unix_io
    path
    ~expected_end_offset
    suffix
;;

let append_private_jsonl_durable_locked_with_end_offset_result path suffix =
  append_private_jsonl_durable_locked_with_expected_end_offset_result
    path
    ~expected_end_offset:None
    suffix
;;

let append_private_jsonl_durable_locked_at_end_offset_result
      ?validate_last_row
      path
      ~expected_end_offset
      suffix
  =
  append_private_jsonl_durable_locked_with_expected_end_offset_result
    ?validate_last_row path
    ~expected_end_offset:(Some expected_end_offset)
    suffix
;;

let append_private_jsonl_durable_locked_result path suffix =
  append_private_jsonl_durable_locked_with_end_offset_result path suffix
  |> private_file_transaction_map ignore
;;

let append_private_jsonl_durable_locked_validated_result ~validate_first_row path suffix =
  append_private_jsonl_durable_locked_with_expected_end_offset_with_io
    ~validate_first_row
    ~io:private_jsonl_transaction_unix_io
    path ~expected_end_offset:None suffix
  |> private_file_transaction_map ignore
;;

let append_private_jsonl_durable_locked_at_end_offset_with_io_for_testing
      ~io
      path
      ~expected_end_offset
      suffix
  =
  append_private_jsonl_durable_locked_with_expected_end_offset_with_io
    ~io
    path
    ~expected_end_offset:(Some expected_end_offset)
    suffix
;;

let append_jsonl (path : string) (json : Yojson.Safe.t) : unit =
  test_exec_home_guard ~op:"append_jsonl" path;
  let write () =
    mkdir_p_unix (Stdlib.Filename.dirname path);
    let buf = Buffer.create 256 in
    Yojson.Safe.to_buffer buf json;
    Buffer.add_char buf '\n';
    append_lines_unix path (Buffer.contents buf)
  in
  (* Keep the path lock and cached-descriptor lease wholly inside the job.
     The joined result is also the caller's commit-acknowledgement boundary:
     do not add [on_systhread]'s post-write cancellation check here. *)
  match execution_context () with
  | Non_eio -> write ()
  | Eio_fiber ->
    Fs_compat_internal.Systhread_host.run
      ~label:(labelled "fs-compat-append-jsonl" path) write

let append_jsonl_rows_using append (path : string) (rows : string) : unit =
  test_exec_home_guard ~op:"append_jsonl_rows" path;
  let write () =
    mkdir_p_unix (Stdlib.Filename.dirname path);
    append path rows
  in
  (* The same boundary as [append_jsonl]: the joined result is the caller's
     commit acknowledgement, with no cancellation check after the write. *)
  match execution_context () with
  | Non_eio -> write ()
  | Eio_fiber ->
    Fs_compat_internal.Systhread_host.run
      ~label:(labelled "fs-compat-append-jsonl" path) write

let append_jsonl_rows = append_jsonl_rows_using append_lines_unix

let locked_append_write_for_testing = Atomic.make None
let with_locked_jsonl_write_for_testing ~prepare f =
  let previous = Atomic.exchange locked_append_write_for_testing (Some prepare) in
  Fun.protect ~finally:(fun () -> Atomic.set locked_append_write_for_testing previous) f

let append_jsonl_rows_locked path rows =
  let write = match Atomic.get locked_append_write_for_testing with
    | Some prepare -> prepare ~path
    | None -> Unix.single_write_substring in
  append_jsonl_rows_using (append_lines_locked_unix ~write) path rows

let append_jsonl_batch (path : string) (jsons : Yojson.Safe.t list) : unit =
  if jsons = [] then ()
  else begin
    test_exec_home_guard ~op:"append_jsonl_batch" path;
    let write () =
      mkdir_p_unix (Stdlib.Filename.dirname path);
      let buf = Buffer.create 4096 in
      List.iter (fun json ->
        Yojson.Safe.to_buffer buf json;
        Buffer.add_char buf '\n'
      ) jsons;
      append_lines_unix path (Buffer.contents buf)
    in
    match execution_context () with
    | Non_eio -> write ()
    | Eio_fiber ->
      Fs_compat_internal.Systhread_host.run
        ~label:(labelled "fs-compat-append-jsonl-batch" path) write
  end
;;
