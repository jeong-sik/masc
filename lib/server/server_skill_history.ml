(** Keep the exact bytes the editor has read under the package lock. *)
module Update = Workspace_skill_update
open Result.Syntax

let ensure_parent ~ownership_root directory =
  let* chain =
    Fs_compat.owned_directory_paths ~ownership_root directory
    |> Result.map_error Fs_compat.owned_directory_chain_rejection_to_string
  in
  let owned_directory stats =
    if stats.Unix.st_kind <> Unix.S_DIR || stats.st_uid <> Unix.geteuid ()
       || stats.st_perm land 0o022 <> 0
    then Error "Skill history needs a directory owned and writable only by the server"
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
      let* () = owned_directory stats in
      prepare rest
  in
  let result =
    Eio_guard.run_in_systhread ~label:"skill-history-directory" (fun () ->
      let* () = owned_directory (Unix.lstat ownership_root) in
      prepare chain)
  in
  Eio_guard.check_if_ready ();
  result
;;

let store ~ownership_root (previous : Update.previous_body) bytes =
  let path = Filename.concat ownership_root previous.path in
  let* () = ensure_parent ~ownership_root (Filename.dirname path) in
  let* existing =
    Fs_compat.load_owned_regular_file_with_snapshot
      ~owner_uid:(Unix.geteuid ()) ~single_link:true ~ownership_root path
    |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string
  in
  match existing with
  | Some file when file.snapshot.permissions land 0o077 <> 0 ->
    Error "The existing Skill history file is not private"
  | Some file when not (String.equal file.content bytes) ->
    Error "The stored Skill text differs from the bytes its revision names"
  | Some _ | None ->
    (* A previous rename may have succeeded while the directory sync failed.
       Recommit matching bytes through the same file and directory syncs. *)
    Keeper_fs.save_bytes_durable_atomic ~ownership_root path bytes
    |> Result.map_error Keeper_fs.durable_write_error_to_string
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
  | Error detail -> Error detail
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception (Unix.Unix_error _ | Sys_error _ as exn) -> Error (Printexc.to_string exn)
;;
