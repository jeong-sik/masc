type root =
  | Slack_guests of { base_path : string; keeper_name : string }
  | Forks of { base_path : string }
  | Patch_walks of { base_path : string }

type kind = Guest | Fork | Patch

type walk_base = string

let forks_dirname = "keeper-fork-walks"

let walks_dir = function
  | Forks {base_path} ->
    Ok (Filename.concat (Common.masc_dir_from_base_path ~base_path) forks_dirname)
  (* Under the Patchbay's own records, never under a Keeper's
     folder: a patch walk writes nothing its host Keeper keeps. *)
  | Patch_walks {base_path} ->
    Ok (Filename.concat
          (Filename.concat (Common.masc_dir_from_base_path ~base_path) Common.patchbay_dirname)
          "walk-runs")
  | Slack_guests {base_path; keeper_name} ->
    Keeper_id.Keeper_name.of_string keeper_name
    |> Result.map (fun (_ : Keeper_id.Keeper_name.t) ->
      Filename.concat
        (Keeper_slack_guest_conversation.guests_dir ~base_path ~engine_name:keeper_name)
        "walks")
;;

let valid_id root walk_id =
  match root with
  | Slack_guests _ | Patch_walks _ -> Safe_identifier.is_portable_name walk_id
  | Forks _ ->
    String.length walk_id = 64
    && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) walk_id
;;

let base root ~walk_id =
  Result.bind (walks_dir root) (fun walks ->
    if valid_id root walk_id
    then Ok (Filename.concat walks walk_id)
    else Error (Safe_identifier.portable_name_error ~field:"walk id"))
;;

let throwaway_keeper_name kind walk_base =
  let hex = Agent_core_sha256.(digest_string walk_base |> to_hex) in
  match kind with
  | Guest -> "slack-guest-" ^ String.sub hex 0 16
  | Patch -> "patch-walk-" ^ String.sub hex 0 16
  | Fork ->
    let prefix = "fork-" in
    let digits = min (String.length hex)
        (Keeper_id.Keeper_name.max_length - String.length prefix) in
    prefix ^ String.sub hex 0 digits
;;

(* By [lstat]: a symbolic link to a directory is not one. *)
let is_directory_here path =
  match Unix.lstat path with
  | st -> st.Unix.st_kind = Unix.S_DIR
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false
;;

let leftover_walk_bases root =
  Result.bind (walks_dir root) (fun walks ->
    try
      match Unix.lstat walks with
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
      | st ->
        if st.Unix.st_kind = Unix.S_DIR
        then
          Sys.readdir walks
          |> Array.to_list
          |> List.filter (valid_id root)
          |> List.map (Filename.concat walks)
          |> List.filter is_directory_here
          |> List.sort String.compare
          |> Result.ok
        else Error (Printf.sprintf "%s is not a directory" walks)
    with
    | Sys_error detail -> Error detail
    | Unix.Unix_error (error, _, path) ->
      Error (Printf.sprintf "%s: %s" path (Unix.error_message error)))
;;

type removal_error =
  | Config_dir_refused of string
  | Not_an_owned_directory of string
  | Io_failed of
      { path : string
      ; detail : string
      }

let removal_error_to_string = function
  | Config_dir_refused detail -> detail
  | Not_an_owned_directory path ->
    Printf.sprintf "%s is not a directory of the current user; nothing under it is removed" path
  | Io_failed { path; detail } -> Printf.sprintf "%s: %s" path detail
;;

let io_failed ~path error operation =
  Io_failed { path; detail = Printf.sprintf "%s: %s" operation (Unix.error_message error) }
;;

(* Removes [path] and what is under it by [lstat], so a symbolic link is
   unlinked and never followed. It goes on past a failure and adds every
   failure to [failures], newest first. A directory is removed only when
   everything in it was, so each failure is told once, where it happened. *)
let rec remove_tree path failures =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> failures
  | exception Unix.Unix_error (error, operation, _) -> io_failed ~path error operation :: failures
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    (match Sys.readdir path with
     | exception Sys_error detail -> Io_failed { path; detail } :: failures
     | names ->
       (match
          Array.fold_left
            (fun inner name -> remove_tree (Filename.concat path name) inner)
            []
            names
        with
        | [] ->
          (match Unix.rmdir path with
           | () -> failures
           | exception Unix.Unix_error (error, operation, _) ->
             io_failed ~path error operation :: failures)
        | _ :: _ as inner -> inner @ failures))
  | { Unix.st_kind = Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } ->
    (match Unix.unlink path with
     | () -> failures
     | exception Unix.Unix_error (error, operation, _) ->
       io_failed ~path error operation :: failures)
;;

type found =
  | Owned_directory
  | Missing of string  (** The call that found nothing. *)

(* By [lstat], so a symbolic link is not a directory. One of another user
   is refused as a link is. *)
let find_directory path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, operation, _) -> Ok (Missing operation)
  | exception Unix.Unix_error (error, operation, _) -> Error (io_failed ~path error operation)
  | st when st.Unix.st_kind = Unix.S_DIR && st.Unix.st_uid = Unix.geteuid () -> Ok Owned_directory
  | (_ : Unix.stats) -> Error (Not_an_owned_directory path)
;;

type resolved_walk_base =
  { walk_base : walk_base
  ; canonical_base : string
  }

let resolve_walk_base walk_base =
  Systhread_host.run ~label:"isolated-walk-base-resolve" (fun () ->
    (* A link in place of the walk base could name another base path's
       folder, so the base must be a directory itself. *)
    match find_directory walk_base with
    | Error error -> Error error
    | Ok (Missing operation) -> Error (io_failed ~path:walk_base Unix.ENOENT operation)
    | Ok Owned_directory ->
      (match Unix.realpath walk_base with
       | exception Unix.Unix_error (error, operation, _) ->
         Error (io_failed ~path:walk_base error operation)
       | canonical_base -> Ok { walk_base; canonical_base }))
;;

let resolved_walk_base resolved = resolved.walk_base
let canonical_walk_base resolved = resolved.canonical_base

let remove_private_folders ~config_dir ~canonical_base =
  match Keeper_native_cwd.base_folder ~config_dir ~canonical_base with
  | Error detail -> Error (Config_dir_refused detail, [])
  | Ok None -> Ok ()
  | Ok (Some folder) ->
    Systhread_host.run ~label:"isolated-walk-config-removal" (fun () ->
      (* Both made 0700 for the current user by [private_folder]. *)
      match find_directory (Filename.dirname folder) with
      | Error error -> Error (error, [])
      | Ok (Missing (_ : string)) -> Ok ()
      | Ok Owned_directory ->
        (match find_directory folder with
         | Error error -> Error (error, [])
         | Ok (Missing (_ : string)) -> Ok ()
         | Ok Owned_directory ->
           (match List.rev (remove_tree folder []) with
            | [] -> Ok ()
            | first :: rest -> Error (first, rest))))
;;

let remove_config_folders ~config_dir { walk_base = _; canonical_base } =
  remove_private_folders ~config_dir ~canonical_base
;;

type eviction_failure =
  | Close_raised of string
  | Child_not_reaped
  | Host_folders_left of Runtime_acp_client.folder_left * Runtime_acp_client.folder_left list

type cleanup_failure =
  | Walk_base_unresolved of removal_error
  | Eviction_failed of eviction_failure
  | Config_folders_left of removal_error * removal_error list
  | Walk_base_left of
      { path : string
      ; detail : string
      }

let cleanup_failure_to_string = function
  | Walk_base_unresolved error ->
    "walk base not resolved, so nothing was removed: " ^ removal_error_to_string error
  | Eviction_failed (Close_raised detail) -> "ACP host eviction failed: " ^ detail
  | Eviction_failed Child_not_reaped ->
    "an ACP host of the walk has not ended: its child was not reaped"
  | Eviction_failed (Host_folders_left (first, rest)) ->
    "ACP host folders left: "
    ^ String.concat "; " (List.map Runtime_acp_client.folder_left_to_string (first :: rest))
  | Config_folders_left (first, rest) ->
    "config folders left: "
    ^ String.concat "; " (List.map removal_error_to_string (first :: rest))
  | Walk_base_left { path; detail } -> Printf.sprintf "walk base %s left: %s" path detail
;;

let unix_failure error operation path =
  Printf.sprintf "%s %s: %s" operation path (Unix.error_message error)
;;

(* The folders above the walk base are made [0o700] where missing. One that
   exists may be a link to a folder, as the rest of a Keeper's folders may.
   The walk base itself must be new: a base that exists may still be
   another walk's. *)
let make_walk_base walk_base =
  let unmade path detail = Error (path, detail) in
  let rec ensure_directory path =
    match Unix.stat path with
    | { Unix.st_kind = Unix.S_DIR; _ } -> Ok ()
    | { Unix.st_kind = Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK
      ; _
      } -> unmade path "not a directory"
    | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
      Result.bind (ensure_directory (Filename.dirname path)) (fun () ->
        match Unix.mkdir path 0o700 with
        | () -> Ok ()
        | exception Unix.Unix_error (Unix.EEXIST, _, _) ->
          (* A concurrent mkdir can win. A dangling link also reports
             EEXIST, so recheck once without recursively retrying. *)
          (match Unix.stat path with
           | stat -> if stat.st_kind = Unix.S_DIR then Ok () else unmade path "not a directory"
           | exception Unix.Unix_error (error, operation, _) ->
             unmade path (unix_failure error operation path))
        | exception Unix.Unix_error (error, operation, _) ->
          unmade path (unix_failure error operation path))
    | exception Unix.Unix_error (error, operation, _) ->
      unmade path (unix_failure error operation path)
  in
  Systhread_host.run ~label:"isolated-walk-base" (fun () ->
    Result.bind (ensure_directory (Filename.dirname walk_base)) (fun () ->
      match Unix.mkdir walk_base 0o700 with
      | () -> Ok ()
      | exception Unix.Unix_error (error, operation, _) ->
        unmade walk_base (unix_failure error operation walk_base)))
;;

type acquisition_error =
  | Not_created of string * string
  | Unresolved of removal_error

let acquire ~after_create workspace =
  Eio.Fiber.check ();
  Eio.Cancel.protect (fun () ->
    match make_walk_base workspace with
    | Error (path, detail) -> Error (Not_created (path, detail))
    | Ok () ->
      after_create ();
      resolve_walk_base workspace |> Result.map_error (fun e -> Unresolved e))
;;

let remove_walk_base resolved =
  let path = canonical_walk_base resolved in
  match Fs_compat.remove_tree path with
  | () -> Ok ()
  | exception Unix.Unix_error (error, operation, failed) ->
    Error (Walk_base_left { path; detail = unix_failure error operation failed })
  | exception Sys_error detail -> Error (Walk_base_left { path; detail })
;;

(* Config folders first, so a base left behind still names them for
   {!sweep_leftovers}. *)
let remove_walk_files ~config_dir resolved =
  match remove_config_folders ~config_dir resolved with
  | Error (first, rest) -> Error (Config_folders_left (first, rest))
  | Ok () -> remove_walk_base resolved
;;

(* The ACP pool closes a host with its own errors as exceptions, the first
   one raised again after every close ran. A host that did not close, or
   whose child was not reaped, may still write in the config folders, so
   nothing is removed after it. A host whose own folders stayed is a
   failure too, and the walk's files stay with it, as after every eviction
   failure. *)
let evicted evict =
  match evict () with
  | Runtime_acp_client.Closed -> Ok ()
  | Runtime_acp_client.Child_not_reaped -> Error (Eviction_failed Child_not_reaped)
  | Runtime_acp_client.Host_folders_left (first, rest) ->
    Error (Eviction_failed (Host_folders_left (first, rest)))
  | exception exn ->
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    Error (Eviction_failed (Close_raised (Printexc.to_string exn)))
;;

let clean_up_with ~evict ~config_dir resolved =
  Eio.Cancel.protect (fun () ->
    Result.bind (evicted evict) (fun () -> remove_walk_files ~config_dir resolved))
;;

(* A completion review's temporary root has no walk base, but its official
   client makes the same private folders, named for the root, and an ACP host
   of the review stays pooled under the review's own name after the turn. The
   host is closed first, so no folder is removed under a live host. *)
let release_review_folders ~config_dir ~keeper_name ~canonical_base =
  Eio.Cancel.protect (fun () ->
    Result.bind
      (evicted (fun () -> Keeper_acp_runtime.evict_keeper ~keeper_name))
      (fun () ->
         remove_private_folders ~config_dir ~canonical_base
         |> Result.map_error (fun (first, rest) -> Config_folders_left (first, rest))))
;;

let clean_up ~config_dir ~keeper_name resolved =
  clean_up_with
    ~evict:(fun () -> Keeper_acp_runtime.evict_keeper ~keeper_name)
    ~config_dir
    resolved
;;

let with_workspace ~after_create ~config_dir kind workspace use =
  let keeper_name = throwaway_keeper_name kind workspace in
  match acquire ~after_create workspace with
  | Error _ as error -> Eio.Fiber.check (); error
  | Ok resolved ->
    let cleanup () = clean_up ~config_dir ~keeper_name resolved in
    match (Eio.Fiber.check (); use resolved) with
    | value ->
      let cleanup_result = cleanup () in
      Eio.Fiber.check ();
      Ok (value, cleanup_result)
    | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      let left detail = Log.Keeper.error ~keeper_name "isolated walk cleanup: %s" detail in
      (match cleanup () with
       | Ok () -> ()
       | Error failure -> left (cleanup_failure_to_string failure)
       | exception error -> left (Printexc.to_string error));
      Printexc.raise_with_backtrace exn backtrace
;;

module For_testing = struct
  let with_workspace = with_workspace
end

let with_workspace ~config_dir kind workspace use =
  with_workspace ~after_create:ignore ~config_dir kind workspace use
;;
