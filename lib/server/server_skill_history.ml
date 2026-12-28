(** Preserve the exact bytes read under the editor's package lock. *)
module Update = Workspace_skill_update
open Result.Syntax

type problem =
  | Root_unavailable
  | Directory_unavailable
  | Archive_unreadable
  | Archive_not_private
  | Archive_mismatch
  | Storage_failed

(* Only these descriptions leave the server. Filesystem errors and the names
   of private source folders belong in the local diagnostic. *)
let describe = function
  | Root_unavailable ->
    "root_unavailable",
    "Check the owner and permissions of the workspace or Skill source root."
  | Directory_unavailable ->
    "directory_unavailable",
    "Check that the history directory can be created and is not a link or writable by others."
  | Archive_unreadable ->
    "archive_unreadable",
    "Check that the existing archive is a readable file owned by the server with no other links."
  | Archive_not_private ->
    "archive_not_private",
    "Check that the existing archive is accessible only to its owner."
  | Archive_mismatch ->
    "archive_mismatch",
    "The archived text does not match its revision. Keep both files and compare them."
  | Storage_failed ->
    "storage_failed",
    "The archive write could not be confirmed. Check free space and storage errors."
;;

let reason problem = fst (describe problem)
let guidance problem = snd (describe problem)

let protect_io problem operation =
  try operation () with
  | (Unix.Unix_error _ | Sys_error _) as exn -> Error (problem, Printexc.to_string exn)
;;

let ensure_parent ~ownership_root directory =
  let* chain =
    Fs_compat.owned_directory_paths ~ownership_root directory
    |> Result.map_error (fun error ->
      Directory_unavailable, Fs_compat.owned_directory_chain_rejection_to_string error)
  in
  let owned_directory problem stats =
    if stats.Unix.st_kind <> Unix.S_DIR || stats.st_uid <> Unix.geteuid ()
       || stats.st_perm land 0o022 <> 0
    then Error (problem, "Skill history needs a directory owned and writable only by the server")
    else Ok ()
  in
  let rec prepare = function
    | [] -> Ok ()
    | path :: rest ->
      let stats =
        match Unix.lstat path with
        | stats -> stats
        | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
          (try Unix.mkdir path 0o700 with
           | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
          Directory_fsync.run (Filename.dirname path);
          Unix.lstat path
      in
      let* () = owned_directory Directory_unavailable stats in
      prepare rest
  in
  let result =
    Eio_guard.run_in_systhread ~label:"skill-history-directory" (fun () ->
      let* () =
        protect_io Root_unavailable (fun () ->
          owned_directory Root_unavailable (Unix.lstat ownership_root))
      in
      protect_io Directory_unavailable (fun () -> prepare chain))
  in
  Eio_guard.check_if_ready ();
  result
;;

let store ~ownership_root (previous : Update.previous_body) bytes =
  let path = Filename.concat ownership_root previous.path in
  let* () = ensure_parent ~ownership_root (Filename.dirname path) in
  let* existing =
    protect_io Archive_unreadable (fun () ->
      Fs_compat.load_owned_regular_file_with_snapshot
        ~owner_uid:(Unix.geteuid ()) ~single_link:true ~ownership_root path
      |> Result.map_error (fun error ->
        Archive_unreadable, Fs_compat.owned_regular_file_read_error_to_string error))
  in
  match existing with
  | Some file when file.snapshot.permissions land 0o077 <> 0 ->
    Error (Archive_not_private, "The existing Skill history file is not private")
  | Some file when not (String.equal file.content bytes) ->
    Error (Archive_mismatch, "The stored Skill text differs from the bytes its revision names")
  | Some _ | None ->
    (* A previous rename may have succeeded while the directory sync failed.
       Recommit matching bytes through the same file and directory syncs. *)
    protect_io Storage_failed (fun () ->
      Keeper_fs.save_bytes_durable_atomic ~ownership_root path bytes
      |> Result.map_error (fun error -> Storage_failed, Keeper_fs.durable_write_error_to_string error))
;;

let keep ~base_path ~source_root ~anchor ~revision bytes =
  (* A source id is configurable. Only the anchor tells us whether this
     text belongs to the workspace or must stay at its own source. *)
  let root, ownership_root =
    match anchor with
    | Skill_source_config.Base_path -> Update.Workspace_root, base_path
    | User_home | Absolute -> Update.Source_root, source_root
  in
  let previous = Update.previous_body root revision in
  match store ~ownership_root previous bytes with
  | Ok () -> Ok previous
  | Error (problem, detail) ->
    Log.Server.warn "Skill history could not be written (%s): %s" (reason problem) detail;
    Error problem
;;
