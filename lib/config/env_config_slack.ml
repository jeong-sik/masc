(** Env_config_slack — Slack connector config accessors.

    Centralizes the Slack connector's configuration reads at the config
    boundary. Each Keeper's own app keeps its tokens in its app file, so this
    leaf reads none. *)

open Env_config_core

type connector_state =
  | Enabled
  | Disabled
  | Invalid_configuration of string

(* This config leaf cannot depend on the higher-level runtime path resolver.
   Server bootstrap installs the parsed policy after resolving its config root.
   Atomic access is safe for both Eio callers and standalone config tests. *)
let state = Atomic.make Enabled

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

(* Registered as Toml_only: the store name is only the boot store's slot for
   [slack_socket.ping_interval_sec]. The runtime.toml loader refuses a value
   that is not more than zero. It sits in its own table, not [slack]: a
   registered key makes the loader own its whole table, and [slack] already
   holds keys the connector reads ([enabled], [trigger_policy]). *)
let ping_interval_store_name = "MASC_SLACK_PING_INTERVAL_SEC"
let ping_interval_toml_key = Runtime_toml_namespace.path Slack_socket "ping_interval_sec"

let ping_interval_sec () =
  get_float ~default:(Shipped_runtime_toml.float ping_interval_toml_key) ping_interval_store_name
;;

(* Toml_only, in [slack_socket] with the ping interval. The reconnect waits
   double from the first up to the longest. *)
let reconnect_first_wait_store_name = "MASC_SLACK_RECONNECT_FIRST_WAIT_SEC"
let reconnect_first_wait_toml_key = Runtime_toml_namespace.path Slack_socket "reconnect_first_wait_sec"

let reconnect_first_wait_sec () =
  get_float
    ~default:(Shipped_runtime_toml.float reconnect_first_wait_toml_key)
    reconnect_first_wait_store_name
;;

let reconnect_max_wait_store_name = "MASC_SLACK_RECONNECT_MAX_WAIT_SEC"
let reconnect_max_wait_toml_key = Runtime_toml_namespace.path Slack_socket "reconnect_max_wait_sec"

let reconnect_max_wait_sec () =
  get_float
    ~default:(Shipped_runtime_toml.float reconnect_max_wait_toml_key)
    reconnect_max_wait_store_name
;;

(* Toml_only, in their own table for the reason above. A message's files
   share one download deadline; each request of a file upload gets the
   upload time. *)
let download_deadline_store_name = "MASC_SLACK_FILE_DOWNLOAD_DEADLINE_SEC"
let download_deadline_toml_key = Runtime_toml_namespace.path Slack_files "download_deadline_sec"

let download_deadline_sec () =
  get_float
    ~default:(Shipped_runtime_toml.float download_deadline_toml_key)
    download_deadline_store_name
;;

let upload_timeout_store_name = "MASC_SLACK_FILE_UPLOAD_TIMEOUT_SEC"
let upload_timeout_toml_key = Runtime_toml_namespace.path Slack_files "upload_timeout_sec"

let upload_timeout_sec () =
  get_float
    ~default:(Shipped_runtime_toml.float upload_timeout_toml_key)
    upload_timeout_store_name
;;

(* Toml_only, in its own table for the reason above. The reads made before
   an event is acknowledged get this time: a reaction's reads share it, and a
   message's writer read and channel-name read each get it, one after the
   other. Slack sends the event again when no acknowledgement comes in 3
   seconds. *)
let read_before_ack_store_name = "MASC_SLACK_READ_BEFORE_ACK_SEC"
let read_before_ack_toml_key = Runtime_toml_namespace.path Slack_events "read_before_ack_sec"

let read_before_ack_sec () =
  get_float
    ~default:(Shipped_runtime_toml.float read_before_ack_toml_key)
    read_before_ack_store_name
;;

(* Toml_only, in their own table for the reason above. Each Slack app keeps
   the users.info answers it read; one viewing-context cache serves every
   app. *)
let user_info_ttl_store_name = "MASC_SLACK_USER_INFO_TTL_SEC"
let user_info_ttl_toml_key = Runtime_toml_namespace.path Slack_caches "user_info_ttl_sec"

let user_info_ttl_sec () =
  get_float ~default:(Shipped_runtime_toml.float user_info_ttl_toml_key) user_info_ttl_store_name
;;

let user_info_failure_ttl_store_name = "MASC_SLACK_USER_INFO_FAILURE_TTL_SEC"
let user_info_failure_ttl_toml_key = Runtime_toml_namespace.path Slack_caches "user_info_failure_ttl_sec"

let user_info_failure_ttl_sec () =
  get_float
    ~default:(Shipped_runtime_toml.float user_info_failure_ttl_toml_key)
    user_info_failure_ttl_store_name
;;

let context_max_entries_store_name = "MASC_SLACK_CONTEXT_MAX_ENTRIES"
let context_max_entries_toml_key = Runtime_toml_namespace.path Slack_caches "context_max_entries"

let context_max_entries () =
  get_int
    ~default:(Shipped_runtime_toml.int context_max_entries_toml_key)
    context_max_entries_store_name
;;

