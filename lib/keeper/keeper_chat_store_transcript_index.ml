open Keeper_chat_store_provenance_index
module Sidecar = Keeper_chat_store_index_sidecar

(* The sha256 of the first [length] bytes of one file, as this process read
   them. With it, a process that has read those bytes checks an index's end
   by hashing only the bytes after them. Its size does not grow with the
   file. *)
type hashed_prefix =
  { file_device : int
  ; file_inode : int
  ; length : int
  ; context : Agent_core_sha256.ctx
  }

(* Bytes of the transcript one read hands to the hash. *)
let hash_window_bytes = 1 lsl 20

let digest_hex context = Agent_core_sha256.(to_hex (get context))

(* [context] fed with the bytes [from, until) of the locked [file]. *)
let feed_locked (file : Fs_compat.private_jsonl_locked_file) context ~from ~until =
  let rec feed context offset =
    if offset >= until
    then context
    else (
      let length = Int.min hash_window_bytes (until - offset) in
      let bytes = file.Fs_compat.read_locked ~offset ~length in
      feed (Agent_core_sha256.feed_string context bytes) (offset + length))
  in
  feed context from
;;

let check_prefix kept (file : Fs_compat.private_jsonl_locked_file) (stored : Sidecar.transcript_end) =
  if stored.Sidecar.device <> file.Fs_compat.locked_device
     || stored.Sidecar.inode <> file.Fs_compat.locked_inode
  then Error "the transcript is another file than the one the index folded"
  else if stored.Sidecar.end_offset > file.Fs_compat.locked_length
  then Error "the transcript is shorter than the rows the index folded"
  else (
    let from, context =
      match kept with
      | Some kept
        when kept.file_device = file.Fs_compat.locked_device
             && kept.file_inode = file.Fs_compat.locked_inode
             && kept.length <= stored.Sidecar.end_offset -> kept.length, kept.context
      | Some _ | None -> 0, Agent_core_sha256.init ()
    in
    let context = feed_locked file context ~from ~until:stored.Sidecar.end_offset in
    if String.equal (digest_hex context) stored.Sidecar.prefix_sha256
    then
      Ok
        { file_device = file.Fs_compat.locked_device
        ; file_inode = file.Fs_compat.locked_inode
        ; length = stored.Sidecar.end_offset
        ; context
        }
    else Error "the bytes before the index's end are not the bytes it folded")
;;

(* One per transcript path. [mutex] gives the updates and purges of the path
   their turns; [hashed] is read and written only while [mutex] is held. *)
type entry =
  { mutex : Cross_context_mutex.t
  ; mutable hashed : hashed_prefix option
  }

let registry : (string, entry) Hashtbl.t = Hashtbl.create 16

(* Guards only the table lookups; never yields or performs I/O. *)
let registry_mutex = Stdlib.Mutex.create ()

let entry_of path =
  Stdlib.Mutex.protect registry_mutex (fun () ->
    match Hashtbl.find_opt registry path with
    | Some entry -> entry
    | None ->
      let entry = { mutex = Cross_context_mutex.create (); hashed = None } in
      Hashtbl.add registry path entry;
      entry)
;;

(* What [after] read and checked of the index, handed back with its rows. *)
type checked =
  { stored : Sidecar.transcript_end
  ; prefix : hashed_prefix
  }

let update_indexed_transcript ?verify_rows path decide =
  let entry = entry_of path in
  (* A fiber already cancelled when it asks does nothing, as the Fs update
     alone would not start. The durable lock does not look. *)
  if Eio_guard.is_eio_fiber () then Eio.Fiber.check ();
  Cross_context_mutex.with_durable_lock entry.mutex (fun () ->
    let index_path = Keeper_chat_store_paths.chat_index_path path in
    let kept = entry.hashed in
    (* Set only by an update that ends with the index matching its rows. *)
    let next_hashed = ref None in
    let notes = ref [] in
    let note detail = notes := detail :: !notes in
    (* Set by [after], read by the decision; [after] always runs first. *)
    let sidecar = ref (Error "not opened before the rows were read") in
    let named_end = ref false in
    let close () =
      match !sidecar with
      | Ok sidecar -> Sidecar.close sidecar
      | Error (_ : string) -> ()
    in
    (* The index file is thrown away, not mended: the next update folds the
       transcript from its first row into a new file. Removing it also covers
       a file whose pages SQLite cannot read, where a DELETE would fail too. *)
    let discard sidecar reason =
      note ("removed: " ^ reason);
      next_hashed := None;
      Sidecar.close sidecar;
      match Sidecar.remove index_path with
      | Ok () -> ()
      | Error detail -> note detail
    in
    (* Under the lock: the index's end, when the bytes before it are the
       bytes it folded. *)
    let after (file : Fs_compat.private_jsonl_locked_file) =
      match Sidecar.open_index index_path with
      | Error detail ->
        sidecar := Error detail;
        None
      | Ok { Sidecar.sidecar = opened; remade } ->
        sidecar := Ok opened;
        Option.iter (fun reason -> note ("made again empty: " ^ reason)) remade;
        (* A replay needs the complete original rows from this exact
           locked file. No earlier index prefix stands in for their bytes. *)
        if Option.is_some verify_rows then None else
        (match Sidecar.read_end opened with
         | Error detail ->
           note ("read again from the first row: " ^ detail);
           None
         | Ok None -> None
         | Ok (Some stored) ->
           (match check_prefix kept file stored with
            | Error reason ->
              note ("read again from the first row: " ^ reason);
              None
            | Ok prefix ->
              named_end := true;
              Some
                ( { Fs_compat.device = stored.Sidecar.device
                  ; inode = stored.Sidecar.inode
                  ; end_offset = stored.Sidecar.end_offset
                  }
                , { stored; prefix } )))
    in
    let answer (file : checked Fs_compat.private_jsonl_rows_from_cursor) sidecar =
      let from_start, row_count, context =
        match file.Fs_compat.read with
        | Fs_compat.Rows_after_cursor { stored; prefix } ->
          false, stored.Sidecar.row_count, prefix.context
        | Fs_compat.Rows_from_start ->
          if !named_end
          then note "read again from the first row: no row starts at the index's end";
          true, 0, Agent_core_sha256.init ()
      in
      match scan_transcript_rows ~first_line:(row_count + 1) file.Fs_compat.rows with
      | Error detail as unreadable ->
        (* Nothing of these rows is folded, and the index is thrown away: the
           next update reads the whole transcript again. *)
        discard sidecar detail;
        decide unreadable
      | Ok rows ->
        let context = Agent_core_sha256.feed_string context file.Fs_compat.rows in
        let rows_end = file.Fs_compat.rows_end in
        let transcript_end =
          { Sidecar.device = rows_end.Fs_compat.device
          ; inode = rows_end.Fs_compat.inode
          ; end_offset = rows_end.Fs_compat.end_offset
          ; row_count = row_count + rows.newlines
          ; prefix_sha256 = digest_hex context
          }
        in
        (match Sidecar.fold sidecar ~from_start rows.scanned transcript_end with
         | Error detail ->
           (* The rows before the end are not in hand here once the read
              started after it, so this update cannot fold them again. *)
           discard sidecar detail;
           decide (Error detail)
         | Ok () ->
           next_hashed
           := Some
                { file_device = rows_end.Fs_compat.device
                ; file_inode = rows_end.Fs_compat.inode
                ; length = rows_end.Fs_compat.end_offset
                ; context
                };
           let answered = decide (Ok (Sidecar.index sidecar)) in
           if Sidecar.read_failed sidecar
           then discard sidecar "a stored value could not be read";
           answered)
    in
    let outcome =
      Fun.protect
        ~finally:(fun () ->
          close ();
          entry.hashed <- !next_hashed)
        (fun () ->
           Fs_compat.update_private_jsonl_after_cursor_durable_locked_result
             path
             ~after
             (fun file ->
                Fun.protect ~finally:close (fun () ->
                  match !sidecar with
                  | Ok sidecar ->
                    (match verify_rows with
                     | None -> answer file sidecar
                     | Some verify ->
                       (match verify file.Fs_compat.rows with
                        | Error detail -> decide (Error detail)
                        | Ok () -> answer file sidecar))
                  | Error detail ->
                    decide (Error ("keeper chat index unavailable: " ^ detail)))))
    in
    List.iter
      (fun detail -> Log.Keeper.warn "keeper_chat_store: index of %s: %s" path detail)
      (List.rev !notes);
    outcome)
;;

let read_index ~base_dir ~keeper_name find =
  try
    Keeper_chat_store_paths.ensure_dir_once ~base_dir;
    let path = Keeper_chat_store_paths.chat_path ~base_dir ~keeper_name in
    match update_indexed_transcript path (fun index -> None, Result.bind index find) with
    | Private_file_succeeded result -> result
    | Private_file_succeeded_with_cleanup_failure { cleanup_failure; _ } ->
      Error (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
    | Private_file_failed error
    | Private_file_failed_with_cleanup_failure { error; _ } ->
      Error (Fs_compat.durable_append_error_to_string error)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Sys_error detail -> Error detail
  | Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
;;

let delivered_row_id ~base_dir ~keeper_name provenance =
  (* Reading an index makes the transcript that is not there. *)
  if Fs_compat.file_exists (Keeper_chat_store_paths.chat_path ~base_dir ~keeper_name)
  then read_index ~base_dir ~keeper_name (fun index -> find_indexed_provenance index ~provenance)
  else Ok None
;;

let purge_indexed_transcript path ~remove =
  let entry = entry_of path in
  Cross_context_mutex.with_durable_lock entry.mutex (fun () ->
    (* Keep the registry entry: a queued delivery must not take a different
       mutex after the purge. Forget the index whatever [remove] answers, since
       a failure may follow the unlink. *)
    Fun.protect
      ~finally:(fun () ->
        entry.hashed <- None;
        match Sidecar.remove (Keeper_chat_store_paths.chat_index_path path) with
        | Ok () -> ()
        | Error detail -> Log.Keeper.warn "keeper_chat_store: purge of %s: %s" path detail)
      (fun () -> remove path))
;;
