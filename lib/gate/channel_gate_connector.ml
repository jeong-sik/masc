(** Channel_gate_connector -- connector interface and registry.

    @since 2.260.0 *)

type ready_info = {
  ready_bot_user_id : string;
  ready_at : string;
}

type gateway_state =
  | Gateway_disconnected
  | Gateway_awaiting_hello
  | Gateway_identifying
  | Gateway_resuming
  | Gateway_connected
  | Gateway_reconnect_pending
  | Gateway_failed

type directory_phase =
  | Directory_not_started
  | Directory_refreshing
  | Directory_complete
  | Directory_partial

type directory = {
  phase : directory_phase;
  bot_user_name : string option;
  guild_count : int;
  server_count : int;
  channel_count : int;
  person_count : int;
  authentication_failed : string list;
  permission_denied : string list;
  errors : string list;
  updated_at : string option;
}

type slack_app_phase =
  | Slack_app_verifying
  | Slack_app_open
  | Slack_app_closed
  | Slack_app_refused

type slack_app_row = {
  keeper_name : string;
  phase : slack_app_phase;
  connected : bool;
  gateway_state : gateway_state;
  bot_user_id : string option;
  bot_name : string option;
  workspace_id : string option;
  workspace_name : string option;
  error : string option;
  granted_scopes : string list option;
}

type slack_apps_status = {
  apps : slack_app_row list;
  stray_files : string list;
  folder_error : string option;
}

type config_state =
  | Config_enabled
  | Config_disabled
  | Config_invalid of string

type bot_socket = {
  bot_token_present : bool;
  last_ready_at : string option;
  directory : directory option;
}

type sockets =
  | Bot_socket of bot_socket
  | Keeper_app_sockets of slack_apps_status

type gateway = {
  state : gateway_state;
  enabled : bool;
  config_state : config_state;
  trigger_policy : string;
  sockets : sockets;
}

type target_kind =
  | Channel_target
  | Server_target

type unmentioned =
  | Unmentioned_ignore
  | Unmentioned_passive
  | Unmentioned_wake

type stance = {
  trigger : string option;
  unmentioned : unmentioned;
}

type bound_target = {
  kind : target_kind;
  id : string;
  keeper_name : string;
  stance : stance option;
}

(* A row of a connector that keeps a stance for every row. *)
type stanced_target = {
  row_kind : target_kind;
  row_id : string;
  row_keeper_name : string;
  row_stance : stance;
}

type target_rows =
  | Channel_rows
  | Stanced_rows of stanced_target list

type bindings =
  | Bindings_read of bound_target list
  | Bindings_unreadable of string

type credential_source =
  | Credential_file
  | Credential_env
  | Credential_none

type imessage_poll_state =
  | Imessage_not_started
  | Imessage_polling
  | Imessage_degraded

type imessage_reply_mode =
  | Imessage_self_chat
  | Imessage_source_chat

type imessage_config = {
  reply_mode : string;
  poll_interval_sec : float;
  chat_db_path : string;
  self_chat_guid : string;
  self_chat_guid_configured : bool;
  cursor_path : string;
}

type imessage_status = {
  poll_state : imessage_poll_state;
  reply_mode : imessage_reply_mode;
  self_chat_guid : string;
  cursor_rowid : int;
  chat_db_readable : bool;
}

type runtime =
  | Gateway of gateway
  | Polling of config_state

type snapshot = {
  available : bool;
  connected : bool;
  stale : bool;
  error : string;
  updated_at : string;
  bot_token_present : bool option;
  credential_source : credential_source option;
  imessage : imessage_status option;
  imessage_config : imessage_config option;
  runtime : runtime;
  details : (string * Yojson.Safe.t) list;
  descriptor_details : (string * Yojson.Safe.t) list;
}

type rows = {
  binding_read : (Channel_gate_binding_store.binding list, string) result;
  target_rows : target_rows;
  binding_store_path : string;
  audit_path : string;
  recent_audit : Yojson.Safe.t list;
}

let gateway snapshot =
  match snapshot.runtime with Gateway g -> Some g | Polling _ -> None

let config_state snapshot =
  match snapshot.runtime with Gateway g -> g.config_state | Polling state -> state

let enabled snapshot =
  match snapshot.runtime with
  | Gateway g -> g.enabled
  | Polling Config_enabled -> true
  | Polling (Config_disabled | Config_invalid _) -> false

module type STATUS = sig
  val connector_id : string
  val display_name : string
  val channel : string
  val snapshot : unit -> snapshot
  val status_json : unit -> Yojson.Safe.t
  val connector_json : unit -> Yojson.Safe.t
  val connected : unit -> bool
end

module type ROWS = sig
  include STATUS
  val read : ?audit_limit:int -> unit -> snapshot * rows
  val bind :
    channel_id:string ->
    keeper_name:string ->
    actor_name:string ->
    (Yojson.Safe.t, string) result
  val unbind :
    channel_id:string ->
    actor_name:string ->
    (Yojson.Safe.t, string) result

  val unbind_if_keeper :
    channel_id:string ->
    expected_keeper_name:string ->
    actor_name:string ->
    (Yojson.Safe.t, string) result
  val bound_channels :
    keeper_name:string ->
    (string list, Channel_gate_binding_store.binding_store_error) result
end

type connection =
  | Connected
  | Connected_unavailable
  | Disconnected
  | Offline
  | Stale

let connection ~available ~connected ~stale =
  if not available then if connected then Connected_unavailable else Offline
  else if stale then Stale
  else if connected then Connected
  else Disconnected

(* Wire vocabulary of the [status] field every connector emits from
   [status_json]. Kept here, next to [S], so the connectors and the
   dashboard read the same four values. *)
let connection_label = function
  | Offline | Connected_unavailable -> "offline"
  | Stale -> "stale"
  | Connected -> "connected"
  | Disconnected -> "disconnected"

let gateway_state_label = function
  | Gateway_disconnected -> "disconnected"
  | Gateway_awaiting_hello -> "awaiting_hello"
  | Gateway_identifying -> "identifying"
  | Gateway_resuming -> "resuming"
  | Gateway_connected -> "connected"
  | Gateway_reconnect_pending -> "reconnect_pending"
  | Gateway_failed -> "failed"

let directory_phase_label = function
  | Directory_not_started -> "not_started"
  | Directory_refreshing -> "refreshing"
  | Directory_complete -> "complete"
  | Directory_partial -> "partial"

let target_kind_label = function
  | Channel_target -> "channel"
  | Server_target -> "server"

let unmentioned_label = function
  | Unmentioned_ignore -> "ignore"
  | Unmentioned_passive -> "passive"
  | Unmentioned_wake -> "wake"

let bindings rows =
  match rows.binding_read with
  | Error reason -> Bindings_unreadable reason
  | Ok channel_rows ->
    let channel_targets =
      List.map
        (fun (binding : Channel_gate_binding_store.binding) ->
          { kind = Channel_target
          ; id = binding.channel_id
          ; keeper_name = binding.keeper_name
          ; stance = None
          })
        channel_rows
    in
    (match rows.target_rows with
     | Channel_rows -> Bindings_read channel_targets
     | Stanced_rows targets ->
       Bindings_read
         (List.map
            (fun (target : stanced_target) ->
              { kind = target.row_kind
              ; id = target.row_id
              ; keeper_name = target.row_keeper_name
              ; stance = Some target.row_stance
              })
            targets))

let strings values = `List (List.map (fun value -> `String value) values)

let directory_fields (directory : directory) =
  [ "bot_user_name", `String (Option.value ~default:"" directory.bot_user_name)
  ; "guild_count", `Int directory.guild_count
  ; "directory_state", `String (directory_phase_label directory.phase)
  ; "directory_server_count", `Int directory.server_count
  ; "directory_channel_count", `Int directory.channel_count
  ; "directory_person_count", `Int directory.person_count
  ; "directory_authentication_failed", strings directory.authentication_failed
  ; "directory_permission_denied", strings directory.permission_denied
  ; "directory_errors", strings directory.errors
  ; "directory_updated_at", `String (Option.value ~default:"" directory.updated_at)
  ]

let slack_app_phase_label = function
  | Slack_app_verifying -> "verifying"
  | Slack_app_open -> "open"
  | Slack_app_closed -> "closed"
  | Slack_app_refused -> "refused"

let opt_string_json = function
  | None -> `Null
  | Some value ->
    let trimmed = String.trim value in
    if String.equal trimmed "" then `Null else `String trimmed

let slack_app_row_json (row : slack_app_row) =
  `Assoc
    [ "keeper_name", `String row.keeper_name
    ; "phase", `String (slack_app_phase_label row.phase)
    ; "connected", `Bool row.connected
    ; "gateway_state", `String (gateway_state_label row.gateway_state)
    ; "bot_user_id", opt_string_json row.bot_user_id
    ; "bot_name", opt_string_json row.bot_name
    ; "workspace_id", opt_string_json row.workspace_id
    ; "workspace_name", opt_string_json row.workspace_name
    ; "error", opt_string_json row.error
    ; ( "granted_scopes"
      , match row.granted_scopes with
        | None -> `Null
        | Some scopes -> strings scopes )
    ]

let slack_apps_fields (status : slack_apps_status) =
  [ ( "slack_apps"
    , `Assoc
        [ "apps", `List (List.map slack_app_row_json status.apps)
        ; "stray_files", strings status.stray_files
        ; "folder_error", opt_string_json status.folder_error
        ] )
  ]

let config_state_json = function
  | Config_enabled -> `Assoc [ "state", `String "enabled" ]
  | Config_disabled -> `Assoc [ "state", `String "disabled" ]
  | Config_invalid reason ->
    let trimmed = String.trim reason in
    let reason =
      if String.equal trimmed "" then "invalid connector configuration"
      else trimmed
    in
    `Assoc [ "state", `String "invalid"; "reason", `String reason ]

let credential_source_label = function
  | Credential_file -> "file"
  | Credential_env -> "env"
  | Credential_none -> "none"

let imessage_poll_state_label = function
  | Imessage_not_started -> "not_started"
  | Imessage_polling -> "polling"
  | Imessage_degraded -> "degraded"

let imessage_reply_mode_label = function
  | Imessage_self_chat -> "self-chat"
  | Imessage_source_chat -> "source-chat"

let imessage_config_json (cfg : imessage_config) =
  `Assoc
    [ "reply_mode", `String cfg.reply_mode
    ; "poll_interval_sec", `Float cfg.poll_interval_sec
    ; "chat_db_path", `String cfg.chat_db_path
    ; "self_chat_guid", `String cfg.self_chat_guid
    ; "self_chat_guid_configured", `Bool cfg.self_chat_guid_configured
    ; "cursor_path", `String cfg.cursor_path
    ]

let imessage_status_fields (im : imessage_status) =
  [ "poll_state", `String (imessage_poll_state_label im.poll_state)
  ; "reply_mode", `String (imessage_reply_mode_label im.reply_mode)
  ; "self_chat_guid", `String im.self_chat_guid
  ; "cursor_rowid", `Int im.cursor_rowid
  ; "chat_db_readable", `Bool im.chat_db_readable
  ]

let sockets_fields = function
  | Bot_socket socket ->
    [ "bot_token_present", `Bool socket.bot_token_present
    ; "last_ready_at", `String (Option.value ~default:"" socket.last_ready_at)
    ]
    @ (match socket.directory with
       | None -> []
       | Some directory -> directory_fields directory)
  | Keeper_app_sockets slack_apps -> slack_apps_fields slack_apps

let gateway_fields (gateway : gateway) =
  [ "gateway_state", `String (gateway_state_label gateway.state)
  ; "trigger_policy", `String gateway.trigger_policy
  ]
  @ sockets_fields gateway.sockets

(* The status projection is flat: a client reads [target_kind] and
   [target_id] without opening the file's nested [target]. [trigger] is [null]
   when the row inherits the connector's policy. *)
let target_json (target : stanced_target) =
  `Assoc
    [ "target_kind", `String (target_kind_label target.row_kind)
    ; "target_id", `String target.row_id
    ; "keeper_name", `String target.row_keeper_name
    ; ( "trigger"
      , match target.row_stance.trigger with
        | None -> `Null
        | Some policy -> `String policy )
    ; "unmentioned", `String (unmentioned_label target.row_stance.unmentioned)
    ]

let rows_fields rows =
  let channel_rows, binding_store_read_ok, binding_store_error =
    match rows.binding_read with
    | Ok rows -> rows, true, ""
    | Error error -> [], false, error
  in
  [ "binding_store_path", `String rows.binding_store_path
  ; "audit_path", `String rows.audit_path
  ; "binding_source", `String "persisted"
  ; "binding_store_read_ok", `Bool binding_store_read_ok
  ; "binding_store_error", `String binding_store_error
  ; "runtime_bindings_count", `Int (List.length channel_rows)
  ; "configured_bindings", `List (List.map Channel_gate_binding_store.binding_json channel_rows)
  ; "recent_audit", `List rows.recent_audit
  ]
  @
  match rows.target_rows with
  | Channel_rows -> []
  | Stanced_rows targets -> [ "configured_targets", `List (List.map target_json targets) ]

let snapshot_fields ?rows snapshot =
  [ "available", `Bool snapshot.available
  ; "connected", `Bool snapshot.connected
  ; "status", `String (connection_label (connection ~available:snapshot.available
      ~connected:snapshot.connected ~stale:snapshot.stale))
  ; "enabled", `Bool (enabled snapshot)
  ; "config_state", config_state_json (config_state snapshot)
  ; "error", `String snapshot.error
  ]
  @ (match rows with
     | None -> []
     | Some rows -> rows_fields rows)
  @ [ "updated_at", `String snapshot.updated_at ]
  @ (match gateway snapshot, snapshot.bot_token_present with
     | None, Some present -> [ "bot_token_present", `Bool present ]
     | Some _, (Some _ | None) | None, None -> [])
  @ (match snapshot.credential_source with
     | None -> []
     | Some src -> [ "credential_source", `String (credential_source_label src) ])
  @ (match snapshot.imessage with
     | None -> []
     | Some im -> imessage_status_fields im)
  @ (match snapshot.imessage_config with
     | None -> []
     | Some cfg -> [ "imessage_config", imessage_config_json cfg ])
  @ (match gateway snapshot with
     | None -> []
     | Some gateway -> gateway_fields gateway)
  @ snapshot.details

let snapshot_status_json ~channel ?rows snapshot =
  `Assoc (("channel", `String channel) :: snapshot_fields ?rows snapshot)

let snapshot_connector_json ~connector_id ~display_name ~channel ?rows snapshot =
  `Assoc
    ([ "connector_id", `String connector_id
     ; "display_name", `String display_name
     ; "channel", `String channel
     ] @ snapshot.descriptor_details @ snapshot_fields ?rows snapshot)

(* Module-level registries: [register] runs during startup while [find]/[all]
   are also reachable from HTTP handlers and tests. Use Stdlib.Mutex because
   callers do not always have an Eio context, and keep the critical sections
   limited to Hashtbl access. A connector in [rows_registry] is also in
   [registry]; one lock covers both, so a reader never sees one without the
   other. *)
let registry : (string, (module STATUS)) Hashtbl.t = Hashtbl.create 4
let rows_registry : (string, (module ROWS)) Hashtbl.t = Hashtbl.create 4
let registry_mu = Stdlib.Mutex.create ()

let with_registry_lock f = Stdlib.Mutex.protect registry_mu f

let register (module C : STATUS) =
  let connector = (module C : STATUS) in
  with_registry_lock (fun () ->
    Hashtbl.replace registry C.connector_id connector;
    Hashtbl.remove rows_registry C.connector_id)

let register_rows (module R : ROWS) =
  let status = (module R : STATUS) in
  let rows = (module R : ROWS) in
  with_registry_lock (fun () ->
    Hashtbl.replace registry R.connector_id status;
    Hashtbl.replace rows_registry R.connector_id rows)

let find name =
  with_registry_lock (fun () -> Hashtbl.find_opt registry name)

let find_rows name =
  with_registry_lock (fun () -> Hashtbl.find_opt rows_registry name)

let all () =
  with_registry_lock (fun () ->
    Hashtbl.fold (fun _k v acc -> v :: acc) registry [])

let all_rows () =
  with_registry_lock (fun () ->
    Hashtbl.fold (fun _k v acc -> v :: acc) rows_registry [])

type reading = {
  connector_id : string;
  display_name : string;
  channel : string;
  snapshot : snapshot;
  rows : rows option;
}

let read_connector ?audit_limit (module C : STATUS) =
  let snapshot, rows =
    match find_rows C.connector_id with
    | Some (module R : ROWS) ->
      let snapshot, rows = R.read ?audit_limit () in
      snapshot, Some rows
    | None -> C.snapshot (), None
  in
  { connector_id = C.connector_id
  ; display_name = C.display_name
  ; channel = C.channel
  ; snapshot
  ; rows
  }

let reading_status_json (r : reading) =
  snapshot_status_json ~channel:r.channel ?rows:r.rows r.snapshot

let reading_connector_json (r : reading) =
  snapshot_connector_json ~connector_id:r.connector_id ~display_name:r.display_name
    ~channel:r.channel ?rows:r.rows r.snapshot

let connectors_json ?(audit_limit = 10) () =
  let readings = List.map (read_connector ~audit_limit) (all ()) in
  let active_count =
    List.fold_left
      (fun count (r : reading) -> if r.snapshot.available then count + 1 else count)
      0 readings
  in
  `Assoc
    [
      ("connectors", `List (List.map reading_connector_json readings));
      ("total", `Int (List.length readings));
      ("active_count", `Int active_count);
      ("generated_at",
       `String (Gate_time_util.iso8601_of_unix (Unix.gettimeofday ())));
    ]
