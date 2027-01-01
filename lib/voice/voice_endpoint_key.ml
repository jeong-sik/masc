(* A voice endpoint that names a key variable sends that
   key, an account of the host. The variable is read only with the proof that
   the access shares the accounts of the host with the request of the caller
   (plan D4d). *)

let missing (adapter : Voice_runtime_overlay.adapter) (endpoint : Voice_config.endpoint) env_name =
  Printf.sprintf
    "voice provider %s (endpoint %s) expects %s to be set to a non-empty value"
    adapter.canonical_name
    endpoint.id
    env_name
;;

let read (_ : Runtime_account_access.host_account) adapter endpoint env_name =
  match Sys.getenv_opt env_name with
  | Some value ->
    let trimmed = String.trim value in
    if trimmed <> "" then Ok trimmed else Error (missing adapter endpoint env_name)
  | None -> Error (missing adapter endpoint env_name)
;;

(* One login for the process: the endpoints of this kind and the model runtimes
   that use the same login share its kept token. *)
let google_token (_ : Runtime_account_access.host_account) (endpoint : Voice_config.endpoint) =
  match Runtime_google_adc.access_token () with
  | Ok token -> Ok (Llm_provider.Secret.header_value token)
  | Error
      ( Llm_provider.Provider_config.Credential_unavailable
      | Llm_provider.Provider_config.Invalid_credential_response ) ->
    Error
      (Printf.sprintf
         "voice endpoint %s has no Google login to send: run gcloud auth \
          application-default login on this computer"
         endpoint.id)
;;

let resolve ~account_request endpoint =
  let of_host read_key =
    match
      Runtime_account_access.authorize_host_for
        account_request
        Runtime_account_access.Voice_endpoint
    with
    | Error refusal -> Error (Runtime_account_access.refusal_to_string refusal)
    | Ok host -> read_key host endpoint
  in
  match Voice_runtime_overlay.endpoint_auth_mode endpoint with
  | No_auth -> Ok ""
  | Api_key env_name ->
    of_host (fun host endpoint ->
      read host (Voice_runtime_overlay.adapter_for_endpoint endpoint) endpoint env_name)
  | Google_login -> of_host google_token
;;

let refused_by_service endpoint =
  match Voice_runtime_overlay.endpoint_auth_mode endpoint with
  | Google_login -> Runtime_google_adc.forget_access_token ()
  | No_auth | Api_key _ -> ()
;;
