module Http = Http_server_eio
module Homes = Runtime_unused_account_homes
module Session = Runtime_setup_login_session
module Setup_actions = Server_runtime_setup_actions

open Result.Syntax

let runtime_root ~base_path = Common.masc_dir_from_base_path ~base_path

(* The account homes are read and removed on a system thread, as their
   folder functions ask of a caller in a fiber. *)
let on_system_thread action = Eio_guard.run_in_systhread ~label:"unused-account-homes" action

let refusal_status : Homes.refusal -> Httpun.Status.t = function
  | Homes.Not_a_home -> `Not_found
  | Homes.Declared -> `Conflict
  | Homes.Unreadable _ -> `Service_unavailable

let refused refusal =
  (match refusal with
   | Homes.Unreadable detail -> Log.Server.warn "The account homes could not be read: %s" detail
   | Homes.Not_a_home | Homes.Declared -> ());
  refusal_status refusal, Homes.refusal_message refusal

(* The home's login key is held by a login on it, or by a removal of it. *)
let home_busy =
  `Conflict, "A login or a removal is running on this account home. Try again when it ends."

(* What the home's key is, as a login of the home binds it: the real path. A
   home that is not there has none, and is no unused home. *)
let home_key ~runtime_root client ~account_id =
  match Runtime_account_home_layout.home ~runtime_root client ~account_id with
  | Error (_ : string) -> Error (refused Homes.Not_a_home)
  | Ok home ->
    (match Fs_compat.realpath home with
     | key -> Ok key
     | exception (Unix.Unix_error _ | Sys_error _) -> Error (refused Homes.Not_a_home))

(* Inside the config write lock: the home is still one no provider of the
   text declares, its references are forgotten, and it is removed. The text
   comes back as it was, so nothing is written. *)
let remove_under_lock ~runtime_root ~runtime_config_path client ~account_id =
  let outcome = ref (Error (`Service_unavailable, "runtime.toml could not be locked or read.")) in
  let edit text =
    outcome :=
      (let* config =
         Runtime_toml.parse_string text
         |> Result.map_error (fun (_ : Runtime_toml.parse_error list) ->
              `Service_unavailable, "runtime.toml does not parse, so the declared homes are unknown.")
       in
       let* home =
         on_system_thread (fun () ->
           Homes.unused_home ~runtime_root ~declared:(Homes.declared config) client ~account_id)
         |> Result.map_error refused
       in
       let* () =
         Runtime_setup_accounts.forget_home ~account_home:home
         |> Result.map_error (fun error ->
              `Service_unavailable, Runtime_setup_accounts.error_message error)
       in
       on_system_thread (fun () -> Homes.remove home)
       |> Result.map_error (fun detail ->
            (* The references are forgotten and the home is still listed, so
               removing it again finishes the work. *)
            Log.Server.warn "The account home %s was not removed completely: %s" home detail;
            ( `Service_unavailable
            , "The account home could not be removed completely. Remove it again." )));
    Ok text
  in
  (match Runtime_config_commit.edit_config_text_if_changed ~runtime_config_path edit with
   | Ok (Runtime_config_commit.Config_text_unchanged _ | Runtime_config_commit.Config_text_committed _) -> ()
   | Error detail ->
     Log.Server.warn "The config lock for an account home removal failed: %s" detail);
  !outcome

let audit state ~actor ~client ~account_id outcome =
  try
    Audit_log.log_action (Mcp_server.workspace_config state) ~agent_id:actor
      ~action:(Audit_log.Custom "account_home_removed")
      ~details:(`Assoc
                  [ "client", `String (Homes.client_to_string client)
                  ; "account_id", `String account_id ])
      ~outcome ()
  with
  | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
  | exn -> Log.Server.warn "The account home removal audit failed: %s" (Printexc.to_string exn)

(* The home of [account_id] goes, holding its login key and then the config
   write lock. *)
let remove_home ~base_path ~actor client ~account_id =
  let runtime_root = runtime_root ~base_path in
  let* account_key = home_key ~runtime_root client ~account_id in
  match
    Session.with_session ~workspace:base_path ~actor:(Session.Agent actor) ~account_key
      (fun (_ : Session.t) ->
         Ok
           (remove_under_lock ~runtime_root
              ~runtime_config_path:(Setup_actions.config_path ~base_path) client ~account_id))
  with
  | Ok outcome -> outcome
  | Error (_ : Session.error) -> Error home_busy

(* The audit row follows the home even when the request is cut off meanwhile. *)
let remove_login state ~actor client ~account_id =
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  let outcome = remove_home ~base_path ~actor client ~account_id in
  Eio.Cancel.protect (fun () ->
    audit state ~actor ~client ~account_id
      (match outcome with
       | Ok () -> Audit_log.Success
       | Error ((_ : Httpun.Status.t), message) -> Audit_log.Failure message));
  outcome

let entry_json (entry : Homes.entry) =
  let account =
    match Runtime_account_email.read_home entry.client ~account_home:entry.home with
    | Ok { email; plan = _; login = _ } ->
      [ "state", `String "read"; "email", `String (Runtime_account_email.to_string email) ]
    | Error (_ : Runtime_account_email.missing) -> [ "state", `String "not_read" ]
  in
  `Assoc
    [ "client", `String (Homes.client_to_string entry.client)
    ; "account_id", `String entry.account_id
    ; "modified_at", `String (Time_codec.rfc3339_of_unix entry.modified)
    ; "account", `Assoc account
    ]

let listed ~base_path =
  let* config =
    Setup_actions.config ~base_path
    |> Result.map_error (fun error -> `Service_unavailable, Setup_actions.error_message error)
  in
  on_system_thread (fun () ->
    Homes.list ~runtime_root:(runtime_root ~base_path) ~declared:(Homes.declared config))
  |> Result.map (fun entries -> `Assoc [ "accounts", `List (List.map entry_json entries) ])
  |> Result.map_error (fun detail -> refused (Homes.Unreadable detail))

let list ~base_path request reqd =
  let status, json =
    match listed ~base_path with
    | Ok json -> `OK, json
    | Error (status, message) -> status, Server_refusal.json message
  in
  Http.Response.json_value ~status ~request ~extra_headers:[ "cache-control", "no-store" ] json reqd

module For_testing = struct
  let remove_home = remove_home
  let listed = listed
end
