open Masc_tui_core
open Masc_tui_net
open Masc_tui_store

let with_account_credential_locked t ep =
  Http_client.with_credential ep (Local_operator_login.credential_value t.Executor_state.account_credential)

let account_endpoint t =
  Stdlib.Mutex.protect t.Executor_state.endpoint_mu (fun () ->
      with_account_credential_locked t (Executor_state.current_endpoint t))

let publish_endpoints_locked t ep =
  let endpoint = with_account_credential_locked t ep in
  if endpoint <> Executor_state.current_endpoint t then (
    t.Executor_state.planning_task_cache <- None;
    t.Executor_state.planning_graphql_cache <- None);
  Atomic.set t.Executor_state.endpoint endpoint;
  Sse_hub.update_endpoint t.Executor_state.sse_hub endpoint

let apply_identity_discovery t ~epoch discovery =
  Stdlib.Mutex.protect t.Executor_state.endpoint_mu (fun () ->
      if Epoch.compare epoch t.Executor_state.identity_health_epoch < 0
         || Epoch.compare epoch (Atomic.get t.Executor_state.stream_epoch) < 0
      then false
      else begin
        t.Executor_state.identity_health_epoch <- epoch;
        t.Executor_state.identity_discovery <- discovery;
        publish_endpoints_locked t (Executor_state.current_endpoint t);
        true
      end)

let clear_in_flight_gets t =
  Stdlib.Mutex.lock t.Executor_state.in_flight_gets_mu;
  Fun.protect
    ~finally:(fun () -> Stdlib.Mutex.unlock t.Executor_state.in_flight_gets_mu)
    (fun () -> Hashtbl.clear t.Executor_state.in_flight_gets)

let set_bearer_token t (tok : string option) =
  Stdlib.Mutex.protect t.Executor_state.endpoint_mu (fun () ->
      t.Executor_state.account_credential <- Local_operator_login.Credential_explicit (Local_operator_login.credential_of_bearer_opt tok);
      publish_endpoints_locked t (Executor_state.current_endpoint t));
  clear_in_flight_gets t

let discovers_local_credentials t =
  Local_operator_login.allow_local_credential_discovery t.Executor_state.cli
  && Stdlib.Mutex.protect t.Executor_state.endpoint_mu (fun () ->
         match t.Executor_state.account_credential with
         | Local_operator_login.Credential_explicit _ -> false
         | Local_operator_login.Credential_discovered_local _ -> true)

let refresh_discovered_credential t =
  if discovers_local_credentials t then
    let fresh =
      Eio_unix.run_in_systhread (fun () -> Local_operator_login.resolve_startup_credential t.Executor_state.cli)
    in
    Stdlib.Mutex.protect t.Executor_state.endpoint_mu (fun () ->
        match t.Executor_state.account_credential with
        | Local_operator_login.Credential_explicit _ -> ()
        | Local_operator_login.Credential_discovered_local _ ->
            t.Executor_state.account_credential <- fresh;
            publish_endpoints_locked t (Executor_state.current_endpoint t))

let with_local_account_credential t fn =
  Stdlib.Mutex.protect t.Executor_state.endpoint_mu (fun () ->
      match t.Executor_state.account_credential with
      | Local_operator_login.Credential_explicit _ -> Error "explicit credential override active"
      | Local_operator_login.Credential_discovered_local _ ->
          (match t.Executor_state.identity_discovery with
           | Executor_state.Account_identity { local_operator = true; _ } -> fn ()
           | Executor_state.Awaiting_health | Executor_state.Account_identity { local_operator = false; _ } ->
               Error "local-login is unavailable on this server"))

let refresh_local_session_via_login t =
  if not (Local_operator_login.allow_local_credential_discovery t.Executor_state.cli) then
    Error "local credential discovery disabled"
  else
    match with_local_account_credential t (fun () -> Ok (Executor_state.current_endpoint t)) with
    | Error _ as err -> err
    | Ok cur_ep -> (
        match
          Local_operator_login.try_local_login_refresh ~io:t.Executor_state.io ~clock:t.Executor_state.clock
            ~base_path:t.Executor_state.cli.base_path cur_ep
        with
        | Error _ as err -> err
        | Ok fresh_cred ->
            with_local_account_credential t (fun () ->
                t.Executor_state.account_credential <- Local_operator_login.Credential_discovered_local fresh_cred;
                publish_endpoints_locked t (Executor_state.current_endpoint t);
                Ok fresh_cred))

let reset_bearer_token_to_default t =
  let fresh = Local_operator_login.resolve_startup_credential t.Executor_state.cli in
  Stdlib.Mutex.protect t.Executor_state.endpoint_mu (fun () ->
      t.Executor_state.account_credential <- fresh;
      publish_endpoints_locked t (Executor_state.current_endpoint t));
  clear_in_flight_gets t

let update_workspace_guard t ~instance_id ~workspace_sha256 =
  let guard : Http_client.workspace_guard =
    { expected_instance = instance_id; expected_workspace = workspace_sha256 }
  in
  Stdlib.Mutex.protect t.Executor_state.endpoint_mu (fun () ->
      publish_endpoints_locked t (Http_client.with_guard (Executor_state.current_endpoint t) guard))

let http_credential_rejected ({ error; _ } : Msg.startup_probe_error) =
  match error with
  | Msg.Http_error { status; _ } -> status = 401 || status = 403
  | Msg.Transport _ | Msg.Decode_error _ | Msg.Workspace_mismatch _ -> false

let fetch_health_with_anon_fallback ~fetch (ep : Http_client.endpoint) =
  match fetch ep with
  | Error err when Http_client.has_credential ep && http_credential_rejected err ->
      fetch (Http_client.with_credential ep Http_client.No_credential)
  | (Ok _ | Error _) as result -> result
