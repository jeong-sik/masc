(** Env_config_slack — Slack connector config and credential accessors.

    Centralizes the Slack Socket Mode credential reads at the config boundary
    so the in-process gateway ({!Server_slack_in_process_gateway}) holds no
    direct [Sys.getenv_opt] calls. Saved [0o600] shared credentials take
    precedence over process env vars when present; absent/blank ⇒ [None]. *)

open Env_config_core

type connector_state =
  | Enabled
  | Disabled
  | Invalid_configuration of string

type credential_source =
  [ `File
  | `Env
  | `None
  ]

(* This config leaf cannot depend on the higher-level runtime path resolver.
   Server bootstrap installs the parsed policy after resolving its config root.
   Atomic access is safe for both Eio callers and standalone config tests. *)
let state = Atomic.make Enabled
let shared_file_tokens : (string * string) option Atomic.t = Atomic.make None

let connector_state () = Atomic.get state

let is_enabled () =
  match connector_state () with
  | Enabled -> true
  | Disabled | Invalid_configuration _ -> false
;;

let configure_connector value = Atomic.set state value

let unavailable_reason () =
  match connector_state () with
  | Enabled -> None
  | Disabled -> Some "Slack connector disabled by [slack] enabled=false"
  | Invalid_configuration detail -> Some detail
;;

let configure_shared_file_tokens = function
  | None -> Atomic.set shared_file_tokens None
  | Some (app_raw, bot_raw) ->
    (match trim_opt (Some app_raw), trim_opt (Some bot_raw) with
     | Some app_token, Some bot_token ->
       Atomic.set shared_file_tokens (Some (app_token, bot_token))
     | Some _, None | None, Some _ | None, None ->
       Atomic.set shared_file_tokens None)
;;

let credential_source_to_string = function
  | `File -> "file"
  | `Env -> "env"
  | `None -> "none"
;;

let shared_credential_source () =
  match Atomic.get shared_file_tokens with
  | Some _ -> `File
  | None ->
    let app_env = Sys.getenv_opt "SLACK_APP_TOKEN" |> trim_opt in
    let bot_env = Sys.getenv_opt "SLACK_BOT_TOKEN" |> trim_opt in
    if Option.is_some app_env || Option.is_some bot_env then `Env else `None
;;

(* Tokens are unprefixed ([SLACK_APP_TOKEN] / [SLACK_BOT_TOKEN]): this matches
   the Slack SDK convention, the dashboard setup guide, and the Discord
   precedent ([DISCORD_BOT_TOKEN]). Credentials are all this leaf reads: the
   trigger policy is a stance the operator writes down, so it comes from
   [slack.trigger_policy] in runtime.toml and has no env plane. *)
let app_token_opt () =
  match connector_state () with
  | Disabled | Invalid_configuration _ -> None
  | Enabled ->
    (match Atomic.get shared_file_tokens with
     | Some (app_token, _) -> Some app_token
     | None -> Sys.getenv_opt "SLACK_APP_TOKEN" |> trim_opt)
;;

(* Registered as Toml_only: the store name is only the boot store's slot for
   [slack_socket.ping_interval_sec]. The runtime.toml loader refuses a value
   that is not more than zero. It sits in its own table, not [slack]: a
   registered key makes the loader own its whole table, and [slack] already
   holds keys the connector reads ([enabled], [trigger_policy]). *)
let ping_interval_store_name = "MASC_SLACK_PING_INTERVAL_SEC"
let ping_interval_toml_key = "slack_socket.ping_interval_sec"

let ping_interval_sec () =
  get_float ~default:(Shipped_runtime_toml.float ping_interval_toml_key) ping_interval_store_name
;;

(* Toml_only, in their own table for the reason above. A message's files
   share one download deadline; each request of a file upload gets the
   upload time. *)
let download_deadline_store_name = "MASC_SLACK_FILE_DOWNLOAD_DEADLINE_SEC"
let download_deadline_toml_key = "slack_files.download_deadline_sec"

let download_deadline_sec () =
  get_float
    ~default:(Shipped_runtime_toml.float download_deadline_toml_key)
    download_deadline_store_name
;;

let upload_timeout_store_name = "MASC_SLACK_FILE_UPLOAD_TIMEOUT_SEC"
let upload_timeout_toml_key = "slack_files.upload_timeout_sec"

let upload_timeout_sec () =
  get_float
    ~default:(Shipped_runtime_toml.float upload_timeout_toml_key)
    upload_timeout_store_name
;;

let bot_token_opt () =
  match connector_state () with
  | Disabled | Invalid_configuration _ -> None
  | Enabled ->
    (match Atomic.get shared_file_tokens with
     | Some (_, bot_token) -> Some bot_token
     | None -> Sys.getenv_opt "SLACK_BOT_TOKEN" |> trim_opt)
;;

let poll_interval_min_sec = 60
