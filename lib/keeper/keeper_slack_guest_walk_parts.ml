module Conversation = Keeper_slack_guest_conversation

let throwaway_name_prefix = "slack-guest-"
let walks_dirname = "walks"

(* As many hex digits as a conversation's file stem. *)
let throwaway_name_hex_digits = 16

type guest_prompt = string

(* [render_prompt_template] refuses a prompt that is empty after trimming. *)
let load_guest_prompt () =
  Prompt_registry.render_prompt_template Prompt_names.keeper_slack_guest []
;;

let system_prompt ~guest_prompt ~persona =
  match String.trim persona with
  | "" -> guest_prompt
  | persona -> String.concat "\n\n" [ "<persona>\n" ^ persona ^ "\n</persona>"; guest_prompt ]
;;

let initial_messages exchanges =
  List.concat_map
    (fun ({ guest; keeper } : Conversation.exchange) ->
       [ Agent_core.Types.user_msg guest.text; Agent_core.Types.assistant_msg keeper.text ])
    exchanges
;;

let person_host ~engine_name =
  Runtime_account_access.person_keeper_of_engine_name engine_name
  |> Result.map (fun (owner, keeper_id) ->
    Keeper_turn_driver.Person_host { owner; keeper_id; engine_name })
;;

let operator_host ~keeper_name = Keeper_turn_driver.Operator_host { keeper_name }

type walk_base = string

let throwaway_keeper_name walk_base =
  let hex = Agent_core_sha256.(digest_string walk_base |> to_hex) in
  throwaway_name_prefix ^ String.sub hex 0 throwaway_name_hex_digits
;;

let walks_dir ~base_path ~keeper_name =
  Keeper_id.Keeper_name.of_string keeper_name
  |> Result.map (fun (_ : Keeper_id.Keeper_name.t) ->
    Filename.concat
      (Conversation.guests_dir ~base_path ~engine_name:keeper_name)
      walks_dirname)
;;

let guest_walk_base ~base_path ~keeper_name ~walk_id =
  Result.bind (walks_dir ~base_path ~keeper_name) (fun walks ->
    if Safe_identifier.is_portable_name walk_id
    then Ok (Filename.concat walks walk_id)
    else Error (Safe_identifier.portable_name_error ~field:"guest walk id"))
;;

(* By [lstat]: a symbolic link to a directory is not one. *)
let is_directory_here path =
  match Unix.lstat path with
  | st -> st.Unix.st_kind = Unix.S_DIR
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false
;;

let leftover_walk_bases ~base_path ~keeper_name =
  Result.bind (walks_dir ~base_path ~keeper_name) (fun walks ->
    try
      match Unix.lstat walks with
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
      | st ->
        if st.Unix.st_kind = Unix.S_DIR
        then
          Sys.readdir walks
          |> Array.to_list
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
  Systhread_host.run ~label:"slack-guest-walk-base-resolve" (fun () ->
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

let remove_config_folders ~config_dir { walk_base = _; canonical_base } =
  match Keeper_native_cwd.base_folder ~config_dir ~canonical_base with
  | Error detail -> Error (Config_dir_refused detail, [])
  | Ok None -> Ok ()
  | Ok (Some folder) ->
    Systhread_host.run ~label:"slack-guest-walk-config-removal" (fun () ->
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
