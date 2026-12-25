open Masc_tui_net
open Masc_tui_store

let replace_credential t credential =
  Account_connection.set_credential t.Executor_state.account credential;
  Coalesced_reads.clear t.Executor_state.in_flight_gets

let set_bearer_token t (tok : string option) =
  replace_credential t
    (Local_operator_login.Credential_explicit (Local_operator_login.credential_of_bearer_opt tok))

let reset_bearer_token_to_default t =
  replace_credential t (Local_operator_login.resolve_startup_credential t.Executor_state.cli)

let refresh_discovered_credential t =
  if Local_operator_login.allow_local_credential_discovery t.Executor_state.cli
     && Account_connection.uses_discovered_credential t.Executor_state.account
  then
    Eio_unix.run_in_systhread (fun () -> Local_operator_login.resolve_startup_credential t.Executor_state.cli)
    |> Account_connection.replace_discovered_credential t.Executor_state.account

let use_session_signed_in_elsewhere t ~refused =
  refresh_discovered_credential t;
  match (Executor_state.current_endpoint t).credential with
  | Http_client.Session_cookie _ as found -> not (Http_client.equal_credential found refused)
  | Http_client.Bearer_token _ | Http_client.No_credential -> false

let refresh_local_session_via_login t =
  let open Result.Syntax in
  let account = t.Executor_state.account in
  let* () =
    if Local_operator_login.allow_local_credential_discovery t.Executor_state.cli then Ok ()
    else Error "local credential discovery disabled"
  in
  let* base_path =
    Result.map_error Workspace_root.error_message t.Executor_state.cli.base_path
  in
  let* endpoint = Account_connection.local_login_endpoint account in
  let* credential =
    Local_operator_login.try_local_login_refresh ~io:t.Executor_state.io ~clock:t.Executor_state.clock
      ~base_path endpoint
  in
  Account_connection.accept_local_login account credential

let update_workspace_guard t ~instance_id ~workspace_sha256 =
  Account_connection.set_workspace_guard t.Executor_state.account
    { Http_client.expected_instance = instance_id; expected_workspace = workspace_sha256 }

let http_credential_rejected ({ error; _ } : Msg.startup_probe_error) =
  match error with
  | Msg.Http_error { status; _ } -> status = 401 || status = 403
  | Msg.Transport _ | Msg.Decode_error _ | Msg.Workspace_mismatch _ -> false

let fetch_health_with_anon_fallback ~fetch (ep : Http_client.endpoint) =
  match fetch ep with
  | Error err when Http_client.has_credential ep && http_credential_rejected err ->
      fetch (Http_client.with_credential ep Http_client.No_credential)
  | (Ok _ | Error _) as result -> result
