module Http = Http_server_eio
module Homes = Runtime_unused_account_homes
module Session = Runtime_setup_login_session
module Setup_actions = Server_runtime_setup_actions

open Result.Syntax

let respond ~status ~request reqd message =
  Http.Response.json_value ~status ~request ~extra_headers:[ "cache-control", "no-store" ]
    (Server_refusal.json message) reqd

let answer ~request reqd json =
  Http.Response.json_value ~request ~extra_headers:[ "cache-control", "no-store" ] json reqd

let runtime_root ~base_path = Common.masc_dir_from_base_path ~base_path

(* The homes the providers of runtime.toml run on: each [account-home], and
   for a Codex or Claude Code provider the home its client resolves, which is
   the inherited CODEX_HOME or CLAUDE_CONFIG_DIR when it declares none. *)
let declared_homes (config : Runtime_schema.config) =
  List.concat_map
    (fun (provider : Runtime_schema.provider) ->
       let declaration = provider.account_home in
       let resolved =
         match Runtime_setup_spec.choice_of_provider provider with
         | Some Runtime_setup_spec.Codex ->
           Runtime_official_account.resolve_home ~client:Runtime_official_account.Codex ~declaration
           |> Result.to_list
         | Some Runtime_setup_spec.Claude_code ->
           Runtime_official_account.resolve_home ~client:Runtime_official_account.Claude_code
             ~declaration
           |> Result.to_list
         | Some
             Runtime_setup_spec.(
               ( Ollama | Llama_cpp | Vllm | Openai_compatible | Messages | Gemini | Vertex_gemini
               | Mistral_vibe | Kimi_acp | Antigravity_acp ))
         | None -> []
       in
       Option.to_list declaration @ resolved)
    config.providers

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

let entry_json (entry : Homes.entry) =
  `Assoc
    [ "client", `String (Homes.client_to_string entry.client)
    ; "account_id", `String entry.account_id
    ; "modified_at", `String (Time_codec.rfc3339_of_unix entry.modified)
    ]

let list ~base_path request reqd =
  let listed =
    let* config = Setup_actions.config ~base_path
      |> Result.map_error Server_setup_account_addition.setup_error in
    on_system_thread (fun () ->
      Homes.list ~runtime_root:(runtime_root ~base_path) ~declared:(declared_homes config))
    |> Result.map_error (fun detail -> refused (Homes.Unreadable detail))
  in
  match listed with
  | Ok entries -> answer ~request reqd (`Assoc [ "accounts", `List (List.map entry_json entries) ])
  | Error (status, message) -> respond ~status ~request reqd message

let parse_home body =
  let expected = "Expected exactly client (codex or claude) and account_id." in
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ -> Error expected
  | `Assoc fields
    when List.sort String.compare (List.map fst fields) = [ "account_id"; "client" ] ->
    (match List.assoc_opt "client" fields, List.assoc_opt "account_id" fields with
     | Some (`String client), Some (`String account_id) ->
       Option.to_result ~none:expected (Homes.client_of_string client)
       |> Result.map (fun client -> client, account_id)
     | _ -> Error expected)
  | _ -> Error expected

(* The home's login key is held by a login on it, or by a check or removal
   of it, which hold the key the same way. *)
let home_busy =
  `Conflict, "A login, a check or a removal is running on this account home. Try again when it ends."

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
  let outcome = ref (Error (refused (Homes.Unreadable "the config lock was not taken"))) in
  let edit text =
    outcome :=
      (let* config =
         Runtime_toml.parse_string text
         |> Result.map_error (fun (_ : Runtime_toml.parse_error list) ->
              `Service_unavailable, "runtime.toml does not parse, so the declared homes are unknown.")
       in
       let* home =
         on_system_thread (fun () ->
           Homes.unused_home ~runtime_root ~declared:(declared_homes config) client ~account_id)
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
  match Runtime.edit_config_text_if_changed ~runtime_config_path edit with
  | Ok (Runtime.Config_text_unchanged _ | Runtime.Config_text_committed _) -> !outcome
  | Error detail ->
    Log.Server.warn "The config lock for an account home removal failed: %s" detail;
    Error (`Service_unavailable, "runtime.toml could not be locked or read.")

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

let remove state ~actor ~body request reqd =
  let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
  let removed =
    let* client, account_id =
      parse_home body |> Result.map_error (fun message -> `Bad_request, message) in
    let outcome = remove_home ~base_path ~actor client ~account_id in
    audit state ~actor ~client ~account_id
      (match outcome with
       | Ok () -> Audit_log.Success
       | Error ((_ : Httpun.Status.t), message) -> Audit_log.Failure message);
    outcome
  in
  match removed with
  | Ok () -> answer ~request reqd (`Assoc [ "ok", `Bool true ])
  | Error (status, message) -> respond ~status ~request reqd message

module For_testing = struct
  let remove_home = remove_home
end
