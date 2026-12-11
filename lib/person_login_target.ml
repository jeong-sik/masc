module Client = Runtime_setup_login_client
open Result.Syntax

type person_refusal =
  | Invalid_integration
  | Not_declared
  | No_login of Server_runtime_setup_actions.error
  | Host_keyring_without_owner of Runtime_setup_login_client.client

let client_display_name = function
  | Client.Codex -> "Codex"
  | Client.Claude -> "Claude Code"
  | Client.Mistral_vibe -> "Mistral Vibe"
  | Client.Kimi_code -> "Kimi Code"
  | Client.Antigravity_acp -> "Antigravity ACP"

let person_refusal_message = function
  | Invalid_integration ->
    "In multi-account mode a login requires a valid integration id."
  | Not_declared ->
    "In multi-account mode a login is of a provider this workspace declares, and it \
     declares none of this id."
  | No_login error -> Server_runtime_setup_actions.error_message error
  | Host_keyring_without_owner client ->
    Printf.sprintf
      "%s is not connected in multi-account mode: its credentials are stored in the shared \
       host OS keyring/CLI store, which has no per-user isolation."
      (client_display_name client)

let person_login_declaration config ~integration_id =
  match Authz_types.Integration_id.of_string integration_id with
  | Error _ -> Error Invalid_integration
  | Ok (_ : Authz_types.Integration_id.t) ->
    (match Runtime_schema.provider_of_id config integration_id with
     | None -> Error Not_declared
     | Some (_ : Runtime_schema.provider) ->
       (match Server_runtime_setup_actions.login_declaration_of_config config ~integration_id with
        | Error error -> Error (No_login error)
        | Ok ((client, _) as declaration) ->
          (match client with
           | (Client.Mistral_vibe | Client.Kimi_code | Client.Antigravity_acp) as client ->
             Error (Host_keyring_without_owner client)
           | Client.Codex | Client.Claude -> Ok declaration)))

let person_client config ~integration_id =
  Result.map fst (person_login_declaration config ~integration_id)

let person_target config ~integration_id =
  let* client, command = person_login_declaration config ~integration_id in
  Server_runtime_setup_actions.resolve_login_target client ~command
  |> Result.map_error (fun error -> No_login error)
