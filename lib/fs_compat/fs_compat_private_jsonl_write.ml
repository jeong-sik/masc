open Fs_compat_durable_append
open Fs_compat_private_jsonl_transaction

module Private_jsonl_absence = struct
  type error =
    | Binding_refused of private_jsonl_transaction_error
    | Operation_failed of private_jsonl_operation_failure

  (* An existing-file open can return ENOENT for a dangling leaf symlink.
     Only actual leaf absence can support the caller's Missing observation. *)
  let check path =
    match private_jsonl_capture Inspect_transaction_path (fun () ->
      match Unix.lstat path with
      | stats -> Some stats
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None) with
    | Error failure -> Error (Operation_failed failure)
    | Ok None -> Ok ()
    | Ok (Some stats) ->
      let error = if stats.Unix.st_kind <> Unix.S_REG
        then Unexpected_transaction_file_kind stats.Unix.st_kind
        else Transaction_path_binding_changed { path } in
      Error (Binding_refused error)
end

let private_jsonl_open_existing ~close_fd path flags =
  (* The type check below needs an opened descriptor. Without O_NONBLOCK,
     opening a FIFO for reading can wait forever before we can reject it. *)
  match Unix.openfile path (Unix.O_CLOEXEC :: Unix.O_NONBLOCK :: flags) 0 with
  | fd ->
    (match
       private_jsonl_validate_open_binding
         ~operation:Inspect_transaction_path
         ~path
         fd
     with
     | Ok () -> Ok (Some fd)
     | Error error ->
       (match private_jsonl_capture Close_transaction_data (fun () -> close_fd fd) with
        | Ok () -> Error error
        | Error cleanup_failure ->
          Error (private_jsonl_add_cleanup_failure error cleanup_failure)))
  | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
    (match Private_jsonl_absence.check path with
     | Ok () -> Ok None
     | Error (Private_jsonl_absence.Binding_refused error) -> Error error
     | Error (Private_jsonl_absence.Operation_failed failure) ->
       Error (Private_jsonl_operation_failed failure))
  | exception (Eio.Cancel.Cancelled _ as cancellation) -> raise cancellation
  | exception exception_ ->
    Error
      (Private_jsonl_operation_failed
         (private_jsonl_failure Open_transaction_data exception_))
;;

let purge_private_jsonl_durable_locked_with_io ~io path =
  let success cursor = Cursor_succeeded cursor in
  with_private_jsonl_stable_lock ~io ~success path @@ fun ~dir ~path ->
  let open Result.Syntax in
  let sync_removed () =
    let* () =
      private_jsonl_capture Sync_removal_parent (fun () ->
        io.before_sync_parent dir;
        fsync_parent_directory dir)
      |> Result.map_error (fun failure -> Private_jsonl_operation_failed failure)
    in
    Ok Private_jsonl_cursor.Missing
  in
  let* opened =
    private_jsonl_open_existing ~close_fd:io.close_fd path
      [ Unix.O_RDONLY ]
  in
  match opened with
  | None -> sync_removed ()
  | Some fd ->
    private_jsonl_with_fd ~close_operation:Close_transaction_data
      ~close_fd:io.close_fd ~success fd (fun () ->
        let* () =
          private_jsonl_validate_open_binding
            ~operation:Inspect_transaction_path
            ~path
            fd
        in
        let* () =
          private_jsonl_capture Remove_transaction_data (fun () -> Unix.unlink path)
          |> Result.map_error (fun failure -> Private_jsonl_operation_failed failure)
        in
        sync_removed ())
;;

let purge_private_jsonl_durable_locked_result path =
  purge_private_jsonl_durable_locked_with_io ~io:private_jsonl_transaction_unix_io path
;;

let purge_private_jsonl_durable_locked_with_io_for_testing =
  purge_private_jsonl_durable_locked_with_io
;;

let rec private_jsonl_read_byte fd byte offset =
  (* See POSIX lseek: no exception confirms the requested absolute offset. *)
  ignore (Unix.lseek fd offset Unix.SEEK_SET : int);
  match Unix.read fd byte 0 1 with
  | 1 -> Bytes.get byte 0
  | 0 -> raise End_of_file
  | count ->
    invalid_arg (Printf.sprintf "single-byte JSONL read returned %d bytes" count)
  | exception Unix.Unix_error (Unix.EINTR, _, _) ->
    private_jsonl_read_byte fd byte offset
;;

let private_jsonl_read_at fd ~offset buffer ~length =
  ignore (Unix.lseek fd offset Unix.SEEK_SET : int);
  let rec fill filled =
    if filled < length
    then
      match Unix.read fd buffer filled (length - filled) with
      | 0 -> raise End_of_file
      | count -> fill (filled + count)
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> fill filled
  in
  fill 0
;;

let private_jsonl_read_chunk_bytes = 65536

(* The last newline in [floor, until). *)
let rec private_jsonl_newline_before fd ~chunk ~until ~floor =
  if until <= floor
  then None
  else (
    let start = Int.max floor (until - Bytes.length chunk) in
    let length = until - start in
    private_jsonl_read_at fd ~offset:start chunk ~length;
    match Bytes.rindex_from_opt chunk (length - 1) '\n' with
    | Some index -> Some (start + index)
    | None -> private_jsonl_newline_before fd ~chunk ~until:start ~floor)
;;

let private_jsonl_tail_start fd ~include_crossing_row ~from =
  if from = 0 || Char.equal (private_jsonl_read_byte fd (Bytes.create 1) (from - 1)) '\n'
  then from, true
  else if include_crossing_row
  then (
    let chunk = Bytes.create (Int.min from private_jsonl_read_chunk_bytes) in
    let start =
      match private_jsonl_newline_before fd ~chunk ~until:(from - 1) ~floor:0 with
      | Some newline -> newline + 1
      | None -> 0
    in
    start, true)
  else from, false
;;

let private_jsonl_validate_complete_tail fd end_offset =
  if end_offset = 0
  then Ok ()
  else
    match private_jsonl_capture Read_transaction_data (fun () ->
      let byte = Bytes.create 1 in
      Char.equal (private_jsonl_read_byte fd byte (end_offset - 1)) '\n')
    with
    | Error failure -> Error (Private_jsonl_operation_failed failure)
    | Ok true -> Ok ()
    | Ok false -> Error (Incomplete_transaction_tail { end_offset })
;;

let private_jsonl_read_exact fd ~from ~end_offset =
  private_jsonl_capture Read_transaction_data (fun () ->
    let length = end_offset - from in
    let bytes = Bytes.create length in
    (* See POSIX lseek: no exception confirms the requested absolute cursor. *)
    ignore (Unix.lseek fd from Unix.SEEK_SET : int);
    let rec read_all offset =
      if offset = length
      then ()
      else
        match Unix.read fd bytes offset (length - offset) with
        | 0 -> raise End_of_file
        | count -> read_all (offset + count)
        | exception Unix.Unix_error (Unix.EINTR, _, _) -> read_all offset
    in
    read_all 0;
    Bytes.unsafe_to_string bytes)
  |> Result.map_error (fun failure -> Private_jsonl_operation_failed failure)
;;

let private_jsonl_verify_chunk_bytes = 65_536

(* [len] bytes of [buf] from [buf_at] against [piece] from [piece_at]: whole
   eight-byte words first, then the remaining bytes one at a time. *)
let range_matches_piece (buf : bytes) ~buf_at piece ~piece_at ~len =
  let word_limit = len - (len land 7) in
  let rec words i =
    if i = word_limit
    then rest i
    else
      Int64.equal
        (Bytes.get_int64_ne buf (buf_at + i))
        (String.get_int64_ne piece (piece_at + i))
      && words (i + 8)
  and rest i =
    i = len
    || (Char.equal (Bytes.get buf (buf_at + i)) (String.get piece (piece_at + i))
        && rest (i + 1))
  in
  words 0
;;

(* Compare [fd]'s bytes [0..end_offset) against [expected] through one bounded
   buffer, so a large JSONL file is never copied onto the major heap for a
   snapshot check. The pieces are walked in file order; a read chunk that
   spans several pieces is compared against each in turn, and a piece longer
   than the buffer is compared across several reads. *)
let private_jsonl_verify_exact_content fd ~(expected : Fs_compat_private_jsonl_content.t)
    ~end_offset =
  if Fs_compat_private_jsonl_content.length expected <> end_offset
  then Ok false
  else if end_offset = 0
  then Ok true
  else
    private_jsonl_capture Read_transaction_data (fun () ->
      (* See POSIX lseek: no exception confirms the requested absolute offset. *)
      ignore (Unix.lseek fd 0 Unix.SEEK_SET : int);
      let buf_len = Int.min private_jsonl_verify_chunk_bytes end_offset in
      let buf = Bytes.create buf_len in
      (* [buf.[used..filled)] holds file bytes read but not yet compared. *)
      let read_offset = ref 0 and filled = ref 0 and used = ref 0 in
      let rec refill () =
        let to_read = Int.min buf_len (end_offset - !read_offset) in
        match Unix.read fd buf 0 to_read with
        | 0 -> raise End_of_file
        | count ->
          read_offset := !read_offset + count;
          filled := count;
          used := 0
        | exception Unix.Unix_error (Unix.EINTR, _, _) -> refill ()
      in
      let rec piece_matches piece piece_at =
        piece_at = String.length piece
        || begin
          if !used = !filled then refill ();
          let buf_at = !used in
          let len = Int.min (String.length piece - piece_at) (!filled - buf_at) in
          used := buf_at + len;
          range_matches_piece buf ~buf_at piece ~piece_at ~len
          && piece_matches piece (piece_at + len)
        end
      in
      Fs_compat_private_jsonl_content.fold_pieces expected ~init:true
        ~f:(fun matched ~offset:_ piece -> matched && piece_matches piece 0))
    |> Result.map_error (fun failure -> Private_jsonl_operation_failed failure)
;;

(* Every participant must retain and use the same stable sibling lock. The
   snapshot binds both a physical replacement and a same-inode payload edit;
   POSIX unlink itself is not an atomic compare-and-unlink against rogue actors
   that bypass this process-owned-directory protocol. *)
let purge_private_jsonl_durable_locked_at_snapshot_with_io ~io path
    ~(expected : private_jsonl_snapshot) =
  let success cursor = Cursor_succeeded cursor in
  with_private_jsonl_stable_lock ~io ~success path @@ fun ~dir ~path ->
  let open Result.Syntax in
  let capture operation f = private_jsonl_capture operation f
    |> Result.map_error (fun failure -> Private_jsonl_operation_failed failure) in
  let sync_removed () =
    let* () = capture Sync_removal_parent (fun () ->
      io.before_sync_parent dir; fsync_parent_directory dir) in
    Ok Private_jsonl_cursor.Missing in
  let* opened = private_jsonl_open_existing ~close_fd:io.close_fd path
      [Unix.O_RDONLY] in
  match opened with
  | None -> sync_removed ()
  | Some fd ->
    private_jsonl_with_fd ~close_operation:Close_transaction_data
      ~close_fd:io.close_fd ~success fd (fun () ->
        let* stats = capture Inspect_transaction_data (fun () -> Unix.fstat fd) in
        let* actual = private_jsonl_cursor_of_stats stats in
        let* () = if Private_jsonl_cursor.equal expected.cursor actual then Ok ()
          else Error (Cursor_mismatch {expected=expected.cursor;actual}) in
        let* matches =
          private_jsonl_verify_exact_content fd
            ~expected:expected.content ~end_offset:stats.Unix.st_size
        in
        let* () = if matches then Ok ()
          else Error (Transaction_content_changed {path}) in
        let* () = private_jsonl_validate_open_binding
            ~operation:Inspect_transaction_path ~path fd in
        let* () = capture Remove_transaction_data (fun () -> Unix.unlink path) in
        sync_removed ())
;;

let purge_private_jsonl_durable_locked_at_snapshot_result path ~expected =
  purge_private_jsonl_durable_locked_at_snapshot_with_io
    ~io:private_jsonl_transaction_unix_io path ~expected
;;

let purge_private_jsonl_durable_locked_at_snapshot_with_io_for_testing =
  purge_private_jsonl_durable_locked_at_snapshot_with_io
;;

let read_private_jsonl_window_locked ~io path ~after ~max_bytes =
  let success read = Read_succeeded read in
  match private_jsonl_open_existing ~close_fd:io.close_fd path [ Unix.O_RDONLY ] with
  | Error _ as error -> error
  | Ok None ->
    let actual = Private_jsonl_cursor.Missing in
    (match after with
     | None -> Ok { bytes = ""; cursor = actual; version = Private_jsonl_version.Absent }
     | Some expected ->
       if Private_jsonl_cursor.equal expected actual
       then Ok { bytes = ""; cursor = actual; version = Private_jsonl_version.Absent }
       else Error (Cursor_mismatch { expected; actual }))
  | Ok (Some fd) ->
    private_jsonl_with_fd
      ~close_operation:Close_transaction_data
      ~close_fd:io.close_fd
      ~success
      fd
      (fun () ->
         match private_jsonl_capture Inspect_transaction_data (fun () -> Unix.fstat fd)
         with
         | Error failure -> Error (Private_jsonl_operation_failed failure)
         | Ok stats ->
           (match private_jsonl_cursor_of_stats stats with
            | Error _ as error -> error
            | Ok actual ->
              (match private_jsonl_validate_complete_tail fd stats.Unix.st_size with
               | Error _ as error -> error
               | Ok () ->
                 let from =
                   match after with
                   | None -> Ok 0
                   | Some expected ->
                     (match
                        Private_jsonl_cursor.prefix_end_offset
                          expected
                          ~device:stats.Unix.st_dev
                          ~inode:stats.Unix.st_ino
                          ~file_length:stats.Unix.st_size
                      with
                      | Some end_offset -> Ok end_offset
                      | None -> Error (Cursor_mismatch { expected; actual }))
                 in
                 (match from with
                  | Error _ as error -> error
                  | Ok from ->
                    let available = stats.Unix.st_size - from in
                    let length =
                      match max_bytes with
                      | None -> available
                      | Some limit -> min limit available
                    in
                    let end_offset = from + length in
                    let cursor =
                      if length = available then Ok actual
                      else private_jsonl_cursor_of_stats { stats with Unix.st_size = end_offset }
                    in
                    Result.bind cursor (fun cursor ->
                      Result.bind (private_jsonl_version_of_stats stats) (fun version ->
                        private_jsonl_read_exact fd ~from ~end_offset
                        |> Result.map (fun bytes -> { bytes; cursor; version })))))))
;;

let read_private_jsonl_locked ~io path ~after =
  read_private_jsonl_window_locked ~io path ~after ~max_bytes:None
;;

let read_private_jsonl_durable_window_with_io ~io path ~after ~max_bytes =
  let success read = Read_succeeded read in
  with_private_jsonl_stable_lock ~io ~success path @@ fun ~dir:_ ~path ->
  read_private_jsonl_window_locked ~io path ~after ~max_bytes
;;

let read_private_jsonl_durable_locked_with_io ~io path ~after =
  read_private_jsonl_durable_window_with_io ~io path ~after ~max_bytes:None
;;

(* What a write or a guard asks of the file besides its cursor. [stats] are
   [fd]'s own. *)
let private_jsonl_verify_expected fd ~path ~stats expected =
  let open Result.Syntax in
  let* matches =
    match expected with
    | Same_content snapshot ->
      private_jsonl_verify_exact_content fd ~expected:snapshot.content
        ~end_offset:stats.Unix.st_size
    | Same_version version ->
      private_jsonl_version_of_stats stats
      |> Result.map (Private_jsonl_version.equal version)
  in
  if matches then Ok () else Error (Transaction_content_changed { path })
;;

let private_jsonl_verify_expected_missing ~path expected =
  let expected_cursor = private_jsonl_expected_cursor expected in
  let actual = Private_jsonl_cursor.Missing in
  if not (Private_jsonl_cursor.equal expected_cursor actual)
  then Error (Cursor_mismatch { expected = expected_cursor; actual })
  else (
    match expected with
    | Same_content snapshot
      when Fs_compat_private_jsonl_content.length snapshot.content <> 0 ->
      Error (Transaction_content_changed { path })
    | Same_content _ | Same_version _ -> Ok ())
;;

(* The open file is the expected one, ends in a whole row and is still what
   [path] names. The stats are the ones the check was made with. *)
let private_jsonl_verify_expected_open fd ~path expected =
  let open Result.Syntax in
  let* stats =
    private_jsonl_capture Inspect_transaction_data (fun () -> Unix.fstat fd)
    |> Result.map_error (fun failure -> Private_jsonl_operation_failed failure)
  in
  let* actual = private_jsonl_cursor_of_stats stats in
  let expected_cursor = private_jsonl_expected_cursor expected in
  let* () =
    if Private_jsonl_cursor.equal expected_cursor actual
    then Ok ()
    else Error (Cursor_mismatch { expected = expected_cursor; actual })
  in
  let* () = private_jsonl_validate_complete_tail fd stats.Unix.st_size in
  let* () = private_jsonl_verify_expected fd ~path ~stats expected in
  let* () = private_jsonl_validate_open_binding ~operation:Inspect_transaction_path ~path fd in
  Ok stats
;;

let verify_private_jsonl_expected_locked ~io path ~expected =
  let open Result.Syntax in
  let success () = private_jsonl_expected_success expected in
  let* opened = private_jsonl_open_existing ~close_fd:io.close_fd path [ Unix.O_RDONLY ] in
  match opened with
  | None -> private_jsonl_verify_expected_missing ~path expected
  | Some fd ->
    private_jsonl_with_fd
      ~close_operation:Close_transaction_data
      ~close_fd:io.close_fd
      ~success
      fd
      (fun () ->
         private_jsonl_verify_expected_open fd ~path expected
         |> Result.map (fun (_ : Unix.stats) -> ()))
;;

let read_private_jsonl_durable_locked_result path ~after =
  read_private_jsonl_durable_locked_with_io
    ~io:private_jsonl_transaction_unix_io
    path
    ~after
;;

let read_private_jsonl_durable_locked_chunk_result path ~after ~max_bytes =
  if max_bytes <= 0 then invalid_arg "private JSONL chunk size must be positive";
  read_private_jsonl_durable_window_with_io
    ~io:private_jsonl_transaction_unix_io path ~after ~max_bytes:(Some max_bytes)
;;

let private_jsonl_last_complete_row_length bytes =
  match String.rindex_opt bytes '\n' with
  | Some index -> index + 1
  | None -> 0
;;

(* Called only under the stable sibling lock, with a writable descriptor.
   Reads the complete store and truncates an incomplete final row. The stable
   append calls it when no cursor is expected; an append at an expected cursor
   and general readers never truncate. *)
let private_jsonl_recover_snapshot fd =
  let open Result.Syntax in
  let capture operation f =
    private_jsonl_capture operation f
    |> Result.map_error (fun failure -> Private_jsonl_operation_failed failure)
  in
  let* stats = capture Inspect_transaction_data (fun () -> Unix.fstat fd) in
  let* version = private_jsonl_version_of_stats stats in
  match private_jsonl_validate_complete_tail fd stats.Unix.st_size with
  | Ok () ->
    private_jsonl_read_exact fd ~from:0 ~end_offset:stats.Unix.st_size
    |> Result.map (fun bytes ->
      { bytes; cursor = Private_jsonl_version.cursor version; version })
  | Error (Incomplete_transaction_tail { end_offset }) ->
    let* bytes = private_jsonl_read_exact fd ~from:0 ~end_offset in
    let complete_length = private_jsonl_last_complete_row_length bytes in
    let* () = capture Truncate_transaction_data (fun () ->
      Unix.ftruncate fd complete_length) in
    let* () = capture Sync_transaction_data (fun () -> Unix.fsync fd) in
    let* truncated_stats = capture Inspect_transaction_data (fun () -> Unix.fstat fd) in
    let* version = private_jsonl_version_of_stats truncated_stats in
    Ok
      { bytes = String.sub bytes 0 complete_length
      ; cursor = Private_jsonl_version.cursor version
      ; version
      }
  (* Recovery is scoped to [Incomplete_transaction_tail]; every other typed
     failure propagates exactly as the general read path surfaces it. *)
  | Error
      ( Stable_lock_contended _
      | Unexpected_stable_lock_permissions _
      | Invalid_stable_lock_state _
      | Cursor_mismatch _
      | Unexpected_transaction_file_kind _
      | Ambiguous_transaction_file_identity _
      | Transaction_path_binding_changed _
      | Transaction_content_changed _
      | Invalid_transaction_suffix
      | Private_jsonl_operation_failed _
      | Rewrite_stage_failed _
      | Rewrite_published_durability_unknown _
      | Transaction_settlement_failed _
      | Transaction_append_failed _ ) as error -> error
;;

let recover_private_jsonl_durable_locked_with_io ~io path =
  let success read = Read_succeeded read in
  with_private_jsonl_stable_lock ~io ~success path @@ fun ~dir:_ ~path ->
  match private_jsonl_open_existing ~close_fd:io.close_fd path [ Unix.O_RDWR ] with
  | Error _ as error -> error
  | Ok None ->
    Ok
      { bytes = ""
      ; cursor = Private_jsonl_cursor.Missing
      ; version = Private_jsonl_version.Absent
      }
  | Ok (Some fd) ->
    private_jsonl_with_fd
      ~close_operation:Close_transaction_data
      ~close_fd:io.close_fd
      ~success
      fd
      (fun () -> private_jsonl_recover_snapshot fd)
;;

let recover_private_jsonl_durable_locked_result path =
  recover_private_jsonl_durable_locked_with_io
    ~io:private_jsonl_transaction_unix_io
    path
;;

let read_private_jsonl_durable_locked_with_io_for_testing ~io path ~after =
  read_private_jsonl_durable_locked_with_io ~io path ~after
;;

let private_jsonl_current_cursor ~io path =
  let success cursor = Cursor_precondition_succeeded cursor in
  match private_jsonl_open_existing ~close_fd:io.close_fd path [ Unix.O_RDONLY ] with
  | Error _ as error -> error
  | Ok None -> Ok Private_jsonl_cursor.Missing
  | Ok (Some fd) ->
    private_jsonl_with_fd
      ~close_operation:Close_transaction_data
      ~close_fd:io.close_fd
      ~success
      fd
      (fun () ->
         match private_jsonl_capture Inspect_transaction_data (fun () -> Unix.fstat fd)
         with
         | Error failure -> Error (Private_jsonl_operation_failed failure)
         | Ok stats ->
           (match private_jsonl_cursor_of_stats stats with
            | Error _ as error -> error
            | Ok cursor ->
              private_jsonl_validate_complete_tail fd stats.Unix.st_size
              |> Result.map (fun () -> cursor)))
;;

let rec link_no_eintr ~src ~dst =
  try Unix.link ~follow:false src dst with
  | Unix.Unix_error (Unix.EINTR, _, _) -> link_no_eintr ~src ~dst
;;

let rec unlink_no_eintr path =
  try Unix.unlink path with
  | Unix.Unix_error (Unix.EINTR, _, _) -> unlink_no_eintr path
;;

let private_jsonl_remove_rewrite_stage temp_path =
  match private_jsonl_capture Remove_rewrite_stage (fun () -> unlink_no_eintr temp_path) with
  | Ok () -> None
  | Error failure ->
    (match failure.exception_ with
     | Unix.Unix_error (error, _, _) when error = Unix.ENOENT -> None
     (* DET-OK: [exn] is open. Every non-ENOENT cleanup exception is preserved
        as typed failure evidence; this arm never chooses a permissive default. *)
     | _ -> Some failure)
;;

let private_jsonl_promote_locked_prep_to_stage ~dir ~prep_path =
  let module Names = Fs_compat_internal.Atomic_temp_name in
  let prep_base = Filename.basename prep_path in
  let prefix_len = String.length Names.private_jsonl_prep_prefix in
  let suffix_len = String.length Names.private_jsonl_prep_suffix in
  let stem =
    if Names.is_private_jsonl_prep_name prep_base
       && String.length prep_base > prefix_len + suffix_len
    then
      String.sub
        prep_base
        prefix_len
        (String.length prep_base - prefix_len - suffix_len)
    else Printf.sprintf "%d" (Unix.getpid ())
  in
  let rec try_link attempt =
    let middle =
      if attempt = 0 then stem else Printf.sprintf "%s_%d" stem attempt
    in
    let stage_name =
      Names.private_jsonl_stage_prefix ^ middle ^ Names.private_jsonl_stage_suffix
    in
    let stage_path = Filename.concat dir stage_name in
    match link_no_eintr ~src:prep_path ~dst:stage_path with
    | () ->
      (match unlink_no_eintr prep_path with
       | () -> stage_path
       | exception exn ->
         let bt = Printexc.get_raw_backtrace () in
         (try unlink_no_eintr stage_path with
          | Unix.Unix_error _ -> ());
         Printexc.raise_with_backtrace exn bt)
    | exception Unix.Unix_error (Unix.EEXIST, _, _) when attempt < 64 ->
      try_link (attempt + 1)
  in
  try_link 0
;;

let private_jsonl_replace_locked
      ?(before_lock_stage = ignore)
      ?(after_promote_stage = ignore)
      ?(lock_stage_fd = Fs_compat_internal.Stage_flock.lock_exclusive_fd)
      ?(dup_stage_fd = fun fd -> Unix.dup ~cloexec:true fd)
      ?before_sync_rewrite_parent
      ~dir
      path
      content
  =
  match private_jsonl_capture Create_rewrite_stage (fun () ->
    (* Open_binary for the same reason as [Atomic_replace.open_atomic_temp_file]:
       the stage file holds the replacement bytes verbatim. Open under the
       non-reclaimable [.prep] name first so an orphan sweep cannot delete an
       unlocked 0-byte staging file before its [flock] lease is held. *)
    Filename.open_temp_file
      ~mode:[ Open_binary ]
      ~temp_dir:dir
      Fs_compat_internal.Atomic_temp_name.private_jsonl_prep_prefix
      Fs_compat_internal.Atomic_temp_name.private_jsonl_prep_suffix)
  with
  | Error failure -> Error (Private_jsonl_operation_failed failure)
  | Ok (prep_path, output) ->
    let descriptor = Unix.descr_of_out_channel output in
    let lease_fd_slot = ref None in
    let close_lease_fd () =
      match !lease_fd_slot with
      | None -> ()
      | Some lease_fd ->
        lease_fd_slot := None;
        (try Unix.close lease_fd with
         | Unix.Unix_error _ -> ())
    in
    Fun.protect ~finally:close_lease_fd @@ fun () ->
    let setup_result =
      match
        private_jsonl_capture Create_rewrite_stage (fun () ->
          before_lock_stage prep_path;
          lock_stage_fd descriptor ~path:prep_path;
          let lease_fd = dup_stage_fd descriptor in
          lease_fd_slot := Some lease_fd;
          private_jsonl_promote_locked_prep_to_stage ~dir ~prep_path)
      with
      | value -> value
      | exception (Eio.Cancel.Cancelled _ as cancellation) ->
        let bt = Printexc.get_raw_backtrace () in
        close_out_noerr output;
        (try unlink_no_eintr prep_path with
         | Unix.Unix_error _ -> ());
        Printexc.raise_with_backtrace cancellation bt
    in
    match setup_result with
    | Error failure ->
      let close_failure =
        match private_jsonl_capture Close_rewrite_stage (fun () -> close_out output) with
        | Ok () -> None
        | Error close_err ->
          close_out_noerr output;
          Some close_err
      in
      let cleanup_failures =
        [ close_failure; private_jsonl_remove_rewrite_stage prep_path ]
        |> List.filter_map Fun.id
      in
      Error (Rewrite_stage_failed { failure; cleanup_failures })
    | Ok temp_path ->
      let output_closed = ref false in
      let stage_published = ref false in
      (try
         let first_failure = ref None in
         let run_until_failure operation f =
           match !first_failure with
           | Some _ -> ()
           | None ->
             (match private_jsonl_capture operation f with
              | Ok () -> ()
              | Error failure -> first_failure := Some failure)
         in
         run_until_failure Create_rewrite_stage (fun () ->
           after_promote_stage temp_path);
         run_until_failure Set_rewrite_stage_permissions (fun () ->
           Unix.fchmod descriptor 0o600);
         run_until_failure Write_rewrite_stage (fun () ->
           output_string output content;
           flush output);
         run_until_failure Sync_rewrite_stage (fun () -> Unix.fsync descriptor);
         let operation_failure = !first_failure in
         let close_failure =
           match
             private_jsonl_capture Close_rewrite_stage (fun () ->
               close_out output;
               output_closed := true)
           with
           | Ok () -> None
           | Error failure ->
             close_out_noerr output;
             output_closed := true;
             Some failure
         in
         match operation_failure, close_failure with
         | Some failure, close_failure ->
           let cleanup_failures =
             [ close_failure; private_jsonl_remove_rewrite_stage temp_path ]
             |> List.filter_map Fun.id
           in
           Error (Rewrite_stage_failed { failure; cleanup_failures })
         | None, Some failure ->
           let cleanup_failures =
             private_jsonl_remove_rewrite_stage temp_path |> Option.to_list
           in
           Error (Rewrite_stage_failed { failure; cleanup_failures })
         | None, None ->
           (match private_jsonl_capture Rename_rewrite_stage (fun () ->
              Unix.rename temp_path path;
              stage_published := true)
            with
            | Error failure ->
              let cleanup_failures =
                private_jsonl_remove_rewrite_stage temp_path |> Option.to_list
              in
              Error (Rewrite_stage_failed { failure; cleanup_failures })
            | Ok () ->
              (match private_jsonl_capture Inspect_rewritten_data (fun () ->
                 Unix.lstat path)
               with
               | Error failure ->
                 Error
                   (Rewrite_published_durability_unknown
                      { cursor = None; failure })
               | Ok stats ->
                 (match private_jsonl_version_of_stats stats with
                  | Error error ->
                    let failure =
                      private_jsonl_failure
                        Inspect_rewritten_data
                        (Failure (private_jsonl_transaction_error_to_string error))
                    in
                    Error
                      (Rewrite_published_durability_unknown
                         { cursor = None; failure })
                  | Ok version ->
                    (match private_jsonl_capture Sync_rewrite_parent (fun () ->
                       Option.iter (fun before_sync -> before_sync dir)
                         before_sync_rewrite_parent;
                       fsync_parent_directory dir)
                     with
                     | Ok () when stats.Unix.st_size = String.length content -> Ok version
                     | Ok () ->
                       Error (Private_jsonl_operation_failed
                         (private_jsonl_failure Inspect_rewritten_data
                            (Failure (Printf.sprintf
                              "post-rewrite size was %d bytes; expected %d"
                              stats.Unix.st_size (String.length content)))))
                     | Error failure ->
                       Error
                         (Rewrite_published_durability_unknown
                            { cursor = Some (Private_jsonl_version.cursor version)
                            ; failure
                            })))))
       with
       | Eio.Cancel.Cancelled _ as cancellation ->
         let bt = Printexc.get_raw_backtrace () in
         if not !output_closed then close_out_noerr output;
         if not !stage_published
         then
           (try unlink_no_eintr temp_path with
            | Unix.Unix_error _ -> ());
         Printexc.raise_with_backtrace cancellation bt)
;;

type private_jsonl_append_observation =
  { before : Unix.stats; after : Unix.stats; suffix : string }

type private_jsonl_append_precondition =
  | Append_without_precondition
  | Append_at_cursor of Private_jsonl_cursor.t
  | Append_to of private_jsonl_expected

(* Returns the version the append left. [success] names it in a settlement
   failure: the caller chooses how, because an at-snapshot append reports the
   snapshot it made. *)
let append_private_jsonl_locked_with_io
      ?(observe=ignore) ?(sync_append=durable_append_unix_io.fsync)
      ~io ~dir path ~precondition ~success suffix =
  if String.equal suffix ""
     || not (Char.equal suffix.[String.length suffix - 1] '\n')
  then Error Invalid_transaction_suffix
  else
    let open Result.Syntax in
    let check_cursor actual =
      let expected = match precondition with
        | Append_without_precondition -> None
        | Append_at_cursor cursor -> Some cursor
        | Append_to expected -> Some (private_jsonl_expected_cursor expected) in
      match expected with
      | Some expected when not (Private_jsonl_cursor.equal expected actual) ->
        Error (Cursor_mismatch { expected; actual })
      | None | Some _ -> Ok ()
    in
    let* existing =
      private_jsonl_open_existing
        ~close_fd:io.close_fd path [ Unix.O_RDWR; Unix.O_APPEND ]
    in
    match existing with
    | None ->
      let* () = check_cursor Private_jsonl_cursor.Missing in
      let* () = match precondition with
        | Append_without_precondition | Append_at_cursor _ -> Ok ()
        | Append_to expected -> private_jsonl_verify_expected_missing ~path expected in
      private_jsonl_replace_locked ~dir path suffix
    | Some fd ->
      private_jsonl_with_fd
        ~close_operation:Close_transaction_data
        ~close_fd:io.close_fd
        ~success
        fd
        (fun () ->
           let capture operation f =
             private_jsonl_capture operation f
             |> Result.map_error (fun failure -> Private_jsonl_operation_failed failure)
           in
           let* stats = capture Inspect_transaction_data (fun () -> Unix.fstat fd) in
           let* actual = private_jsonl_cursor_of_stats stats in
           let* () = check_cursor actual in
           let* append_from =
             match private_jsonl_validate_complete_tail fd stats.Unix.st_size with
             | Ok () -> Ok stats.Unix.st_size
             | Error (Incomplete_transaction_tail _ as error) ->
               (match precondition with
                | Append_at_cursor _ | Append_to _ -> Error error
                | Append_without_precondition ->
                  private_jsonl_recover_snapshot fd
                  |> Result.map (fun (recovered : private_jsonl_read) ->
                    String.length recovered.bytes))
             | Error
                 (( Stable_lock_contended _
                 | Unexpected_stable_lock_permissions _
                 | Invalid_stable_lock_state _
                 | Cursor_mismatch _
                 | Unexpected_transaction_file_kind _
                 | Ambiguous_transaction_file_identity _
                 | Transaction_path_binding_changed _
                 | Transaction_content_changed _
                 | Invalid_transaction_suffix
                 | Private_jsonl_operation_failed _
                 | Rewrite_stage_failed _
                 | Rewrite_published_durability_unknown _
                 | Transaction_settlement_failed _
                 | Transaction_append_failed _ ) as error) -> Error error
           in
           let* () = match precondition with
             | Append_without_precondition | Append_at_cursor _ -> Ok ()
             | Append_to expected ->
               let* () = private_jsonl_verify_expected fd ~path ~stats expected in
               private_jsonl_validate_open_binding
                 ~operation:Inspect_transaction_path ~path fd in
           let* () = capture Set_transaction_data_permissions (fun () ->
             Unix.fchmod fd 0o600) in
           (* See POSIX lseek: O_APPEND owns writes; this resets reads. *)
           ignore (Unix.lseek fd 0 Unix.SEEK_END : int);
           let* () =
             append_fd_durable ~io:{ durable_append_unix_io with fsync = sync_append } ~fd
               ~original_length:append_from suffix
             |> Result.map_error (fun error -> Transaction_append_failed error)
           in
           let* committed_stats = capture Inspect_transaction_data (fun () -> Unix.fstat fd) in
           let expected_size = append_from + String.length suffix in
           let* () =
             if committed_stats.Unix.st_size = expected_size then Ok ()
             else
               Error (Private_jsonl_operation_failed
                 (private_jsonl_failure Inspect_transaction_data
                    (Failure (Printf.sprintf
                      "post-append size was %d bytes; expected %d"
                      committed_stats.Unix.st_size expected_size))))
           in
           let* version = private_jsonl_version_of_stats committed_stats in
           observe {before=stats;after=committed_stats;suffix};
           Ok version)
;;

let append_private_jsonl_durable_stable_with_io
      ?(observe=ignore) ~io path ~precondition suffix =
  if String.equal suffix ""
     || not (Char.equal suffix.[String.length suffix - 1] '\n')
  then Error Invalid_transaction_suffix
  else
    let success version = Cursor_succeeded (Private_jsonl_version.cursor version) in
    with_private_jsonl_stable_lock ~io ~success
      path (fun ~dir ~path ->
        append_private_jsonl_locked_with_io ~observe ~io ~dir path ~precondition ~success suffix)
    |> Result.map Private_jsonl_version.cursor
;;

(* The snapshot after the append holds the earlier pieces and [suffix] as one
   more piece, so the whole file is never copied to describe one row. *)
let append_private_jsonl_snapshot_locked ~io ~dir path ~(expected : private_jsonl_snapshot)
    suffix =
  let content = Fs_compat_private_jsonl_content.append expected.content suffix in
  let snapshot version = { content; cursor = Private_jsonl_version.cursor version } in
  append_private_jsonl_locked_with_io ~io ~dir path
    ~precondition:(Append_to (Same_content expected))
    ~success:(fun version -> Snapshot_succeeded (snapshot version)) suffix
  |> Result.map snapshot
;;

let append_private_jsonl_version_locked ?sync_append ~io ~dir path ~expected suffix =
  append_private_jsonl_locked_with_io ?sync_append ~io ~dir path
    ~precondition:(Append_to (Same_version expected))
    ~success:(fun version -> Version_succeeded version) suffix
;;

let append_private_jsonl_durable_at_snapshot_with_io ~io path ~expected suffix =
  if String.equal suffix ""
     || not (Char.equal suffix.[String.length suffix - 1] '\n')
  then Error Invalid_transaction_suffix
  else
    with_private_jsonl_stable_lock ~io ~success:(fun snapshot -> Snapshot_succeeded snapshot)
      path (fun ~dir ~path ->
        append_private_jsonl_snapshot_locked ~io ~dir path ~expected suffix)
;;

let append_private_jsonl_durable_at_version_with_io ?sync_append ~io path ~expected suffix =
  if String.equal suffix ""
     || not (Char.equal suffix.[String.length suffix - 1] '\n')
  then Error Invalid_transaction_suffix
  else
    with_private_jsonl_stable_lock ~io ~success:(fun version -> Version_succeeded version)
      path (fun ~dir ~path ->
        append_private_jsonl_version_locked ?sync_append ~io ~dir path ~expected suffix)
;;

let append_private_jsonl_durable_stable_result path suffix =
  append_private_jsonl_durable_stable_with_io
    ~io:private_jsonl_transaction_unix_io path ~precondition:Append_without_precondition suffix
;;

let append_private_jsonl_durable_observed_result path suffix =
  let observation = ref None in
  append_private_jsonl_durable_stable_with_io
    ~observe:(fun value -> observation := Some value)
    ~io:private_jsonl_transaction_unix_io path ~precondition:Append_without_precondition suffix
  |> Result.map (fun cursor -> cursor, !observation)
;;

let append_private_jsonl_durable_locked_at_cursor_result path ~expected suffix =
  append_private_jsonl_durable_stable_with_io
    ~io:private_jsonl_transaction_unix_io path ~precondition:(Append_at_cursor expected) suffix
;;

let append_private_jsonl_durable_locked_at_cursor_with_io_for_testing
      ~io path ~expected suffix
  =
  append_private_jsonl_durable_stable_with_io
    ~io path ~precondition:(Append_at_cursor expected) suffix
;;

let append_private_jsonl_durable_locked_at_snapshot_result path ~expected suffix =
  append_private_jsonl_durable_at_snapshot_with_io
    ~io:private_jsonl_transaction_unix_io path ~expected suffix
;;

let append_private_jsonl_durable_locked_at_snapshot_with_io_for_testing
      ~io path ~expected suffix =
  append_private_jsonl_durable_at_snapshot_with_io ~io path ~expected suffix
;;

let append_private_jsonl_durable_locked_at_version_result path ~expected suffix =
  append_private_jsonl_durable_at_version_with_io
    ~io:private_jsonl_transaction_unix_io path ~expected suffix
;;

let append_private_jsonl_durable_locked_at_version_with_io_for_testing
      ?sync_append ~io path ~expected suffix =
  append_private_jsonl_durable_at_version_with_io ?sync_append ~io path ~expected suffix
;;

let rewrite_private_jsonl_durable_locked_at_cursor_with_io
      ?before_sync_rewrite_parent
      ~io
      path
      ~expected
      content
  =
  if not (String.equal content "")
     && not (Char.equal content.[String.length content - 1] '\n')
  then Error Invalid_transaction_suffix
  else
    with_private_jsonl_stable_lock
      ~io
      ~success:(fun cursor -> Cursor_succeeded cursor)
      path
    @@ fun ~dir ~path ->
    match private_jsonl_current_cursor ~io path with
    | Error _ as error -> error
    | Ok actual ->
      if not (Private_jsonl_cursor.equal expected actual)
      then Error (Cursor_mismatch { expected; actual })
      else (
        private_jsonl_replace_locked ?before_sync_rewrite_parent ~dir path content
        |> Result.map Private_jsonl_version.cursor)
;;

let rewrite_private_jsonl_durable_locked_at_cursor_result
      path
      ~expected
      content
  =
  rewrite_private_jsonl_durable_locked_at_cursor_with_io
    ~io:private_jsonl_transaction_unix_io
    path
    ~expected
    content
;;

let rewrite_private_jsonl_durable_locked_at_cursor_with_io_for_testing
      ?before_sync_rewrite_parent
      ~io
      path
      ~expected
      content
  =
  rewrite_private_jsonl_durable_locked_at_cursor_with_io
    ?before_sync_rewrite_parent
    ~io
    path
    ~expected
    content
;;

(* What takes the file's place: text the caller already has, or text made from
   the file's own bytes, which are read under the lock that replaces them. *)
type private_jsonl_replacement =
  | Replace_with of string
  | Replace_from of (string -> string)

let private_jsonl_ends_in_row content =
  String.equal content "" || Char.equal content.[String.length content - 1] '\n'
;;

(* A cursor can repeat after an inode is recycled, so the file is checked
   against more than its cursor under the stable sibling lock before it is
   replaced. *)
let rewrite_private_jsonl_durable_locked_expecting_with_io
      ?before_lock_stage
      ?after_promote_stage
      ?lock_stage_fd
      ?dup_stage_fd
      ?before_sync_rewrite_parent ~io ~success path ~expected replacement =
  let open Result.Syntax in
  with_private_jsonl_stable_lock ~io ~success path @@ fun ~dir ~path ->
  let replace ~read_file =
    let* content =
      match replacement with
      | Replace_with content -> Ok content
      | Replace_from make -> read_file () |> Result.map make
    in
    if not (private_jsonl_ends_in_row content)
    then Error Invalid_transaction_suffix
    else
      private_jsonl_replace_locked
        ?before_lock_stage
        ?after_promote_stage
        ?lock_stage_fd
        ?dup_stage_fd
        ?before_sync_rewrite_parent
        ~dir
        path
        content
  in
  let* opened = private_jsonl_open_existing ~close_fd:io.close_fd path [ Unix.O_RDONLY ] in
  match opened with
  | None ->
    let* () = private_jsonl_verify_expected_missing ~path expected in
    replace ~read_file:(fun () -> Ok "")
  | Some fd ->
    private_jsonl_with_fd ~close_operation:Close_transaction_data ~close_fd:io.close_fd ~success fd
      (fun () ->
        let* stats = private_jsonl_verify_expected_open fd ~path expected in
        replace ~read_file:(fun () ->
          private_jsonl_read_exact fd ~from:0 ~end_offset:stats.Unix.st_size))
;;

let rewrite_private_jsonl_durable_locked_at_snapshot_with_io
      ?before_lock_stage
      ?after_promote_stage
      ?lock_stage_fd
      ?dup_stage_fd
      ?before_sync_rewrite_parent ~io path ~expected content =
  if not (private_jsonl_ends_in_row content)
  then Error Invalid_transaction_suffix
  else
    rewrite_private_jsonl_durable_locked_expecting_with_io
      ?before_lock_stage
      ?after_promote_stage
      ?lock_stage_fd
      ?dup_stage_fd
      ?before_sync_rewrite_parent
      ~io
      ~success:(fun version -> Cursor_succeeded (Private_jsonl_version.cursor version))
      path
      ~expected:(Same_content expected)
      (Replace_with content)
    |> Result.map Private_jsonl_version.cursor
;;

let rewrite_private_jsonl_durable_locked_at_version_with_io
      ?before_sync_rewrite_parent ~io path ~expected make =
  rewrite_private_jsonl_durable_locked_expecting_with_io
    ?before_sync_rewrite_parent
    ~io
    ~success:(fun version -> Version_succeeded version)
    path
    ~expected:(Same_version expected)
    (Replace_from make)
;;

let rewrite_private_jsonl_durable_locked_at_version_result path ~expected make =
  rewrite_private_jsonl_durable_locked_at_version_with_io
    ~io:private_jsonl_transaction_unix_io path ~expected make
;;

let rewrite_private_jsonl_durable_locked_at_version_with_io_for_testing
      ?before_sync_rewrite_parent ~io path ~expected make =
  rewrite_private_jsonl_durable_locked_at_version_with_io
    ?before_sync_rewrite_parent ~io path ~expected make
;;

let rewrite_private_jsonl_durable_locked_at_snapshot_result path ~expected content =
  rewrite_private_jsonl_durable_locked_at_snapshot_with_io
    ~io:private_jsonl_transaction_unix_io path ~expected content
;;

let rewrite_private_jsonl_durable_locked_at_snapshot_with_io_for_testing
      ?before_sync_rewrite_parent ~io path ~expected content =
  rewrite_private_jsonl_durable_locked_at_snapshot_with_io
    ?before_sync_rewrite_parent ~io path ~expected content
;;

let rewrite_private_jsonl_durable_locked_at_snapshot_with_stage_hooks_for_testing
      ?before_lock_stage
      ?after_promote_stage
      ?lock_stage_fd
      ?dup_stage_fd
      ?before_sync_rewrite_parent
      ~io
      path
      ~expected
      content
  =
  rewrite_private_jsonl_durable_locked_at_snapshot_with_io
    ?before_lock_stage
    ?after_promote_stage
    ?lock_stage_fd
    ?dup_stage_fd
    ?before_sync_rewrite_parent
    ~io
    path
    ~expected
    content
;;
