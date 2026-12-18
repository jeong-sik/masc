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

type slack_app_status_kind =
  | Slack_app_shared
  | Slack_app_keeper

type slack_app_phase =
  | Slack_app_not_configured
  | Slack_app_verifying
  | Slack_app_open
  | Slack_app_closed
  | Slack_app_rows_remain
  | Slack_app_refused

type slack_app_row = {
  app_kind : slack_app_status_kind;
  keeper_name : string option;
  phase : slack_app_phase;
  connected : bool;
  gateway_state : gateway_state;
  bot_user_id : string option;
  bot_name : string option;
  workspace_id : string option;
  workspace_name : string option;
  error : string option;
  remaining_channels : string list;
  remaining_direct_messages : string list;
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

type gateway = {
  state : gateway_state;
  bot_token_present : bool;
  app_token_present : bool option;
  enabled : bool;
  config_state : config_state;
  trigger_policy : string;
  last_ready_at : string option;
  directory : directory option;
  slack_apps : slack_apps_status option;
}

type target_kind =
  | Channel_target
  | Server_target
  | Direct_messages_target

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

type direct_messages_row = {
  dm_team_id : string;
  dm_keeper_name : string;
}

type target_rows =
  | Channel_rows
  | Stanced_rows of stanced_target list
  | Channel_and_direct_messages_rows of (direct_messages_row list, string) result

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
  binding_read : (Channel_gate_binding_store.binding list, string) result;
  target_rows : target_rows;
  binding_store_path : string;
  audit_path : string;
  recent_audit : Yojson.Safe.t list;
  updated_at : string;
  bot_token_present : bool option;
  credential_source : credential_source option;
  workspace_id : string option;
  imessage : imessage_status option;
  imessage_config : imessage_config option;
  runtime : runtime;
  details : (string * Yojson.Safe.t) list;
  descriptor_details : (string * Yojson.Safe.t) list;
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

module type S = sig
  val connector_id : string
  val display_name : string
  val channel : string
  val snapshot : ?audit_limit:int -> unit -> snapshot
  val status_json : ?audit_limit:int -> unit -> Yojson.Safe.t
  val connector_json :
    ?audit_limit:int ->
    unit ->
    Yojson.Safe.t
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
  val connected : unit -> bool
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
  | Direct_messages_target -> "direct_messages"

let unmentioned_label = function
  | Unmentioned_ignore -> "ignore"
  | Unmentioned_passive -> "passive"
  | Unmentioned_wake -> "wake"

let bindings snapshot =
  match snapshot.binding_read with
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
    (match snapshot.target_rows with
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
            targets)
     (* The direct-messages file's error is in the connector's [error]; the
        channel rows still route, so they stay listed and unbindable. *)
     | Channel_and_direct_messages_rows (Error _) -> Bindings_read channel_targets
     | Channel_and_direct_messages_rows (Ok rows) ->
       Bindings_read
         (channel_targets
          @ List.map
              (fun (row : direct_messages_row) ->
                { kind = Direct_messages_target
                ; id = row.dm_team_id
                ; keeper_name = row.dm_keeper_name
                ; stance = None
                })
              rows))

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

let slack_app_kind_label = function
  | Slack_app_shared -> "shared"
  | Slack_app_keeper -> "keeper"

let slack_app_phase_label = function
  | Slack_app_not_configured -> "not_configured"
  | Slack_app_verifying -> "verifying"
  | Slack_app_open -> "open"
  | Slack_app_closed -> "closed"
  | Slack_app_rows_remain -> "rows_remain"
  | Slack_app_refused -> "refused"

let opt_string_json = function
  | None -> `Null
  | Some value ->
    let trimmed = String.trim value in
    if String.equal trimmed "" then `Null else `String trimmed

let slack_app_row_json (row : slack_app_row) =
  `Assoc
    [ "kind", `String (slack_app_kind_label row.app_kind)
    ; "keeper_name", opt_string_json row.keeper_name
    ; "phase", `String (slack_app_phase_label row.phase)
    ; "connected", `Bool row.connected
    ; "gateway_state", `String (gateway_state_label row.gateway_state)
    ; "bot_user_id", opt_string_json row.bot_user_id
    ; "bot_name", opt_string_json row.bot_name
    ; "workspace_id", opt_string_json row.workspace_id
    ; "workspace_name", opt_string_json row.workspace_name
    ; "error", opt_string_json row.error
    ; "remaining_channels", strings row.remaining_channels
    ; "remaining_direct_messages", strings row.remaining_direct_messages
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

let gateway_fields (gateway : gateway) =
  [ "gateway_state", `String (gateway_state_label gateway.state)
  ; "bot_token_present", `Bool gateway.bot_token_present
  ]
  @ (match gateway.app_token_present with
     | None -> []
     | Some present -> [ "app_token_present", `Bool present ])
  @ [ "trigger_policy", `String gateway.trigger_policy
    ; "last_ready_at", `String (Option.value ~default:"" gateway.last_ready_at)
    ]
  @ (match gateway.directory with
     | None -> []
     | Some directory -> directory_fields directory)
  @ (match gateway.slack_apps with
     | None -> []
     | Some slack_apps -> slack_apps_fields slack_apps)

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

(* The row as the direct-messages file keeps it. *)
let direct_messages_json (row : direct_messages_row) =
  `Assoc
    [ "team_id", `String row.dm_team_id
    ; "keeper_name", `String row.dm_keeper_name
    ]

let snapshot_fields snapshot =
  let channel_rows, binding_store_read_ok, binding_store_error =
    match snapshot.binding_read with
    | Ok rows -> rows, true, ""
    | Error error -> [], false, error
  in
  [ "available", `Bool snapshot.available
  ; "connected", `Bool snapshot.connected
  ; "status", `String (connection_label (connection ~available:snapshot.available
      ~connected:snapshot.connected ~stale:snapshot.stale))
  ; "enabled", `Bool (enabled snapshot)
  ; "config_state", config_state_json (config_state snapshot)
  ; "error", `String snapshot.error
  ; "binding_store_path", `String snapshot.binding_store_path
  ; "audit_path", `String snapshot.audit_path
  ; "binding_source", `String "persisted"
  ; "binding_store_read_ok", `Bool binding_store_read_ok
  ; "binding_store_error", `String binding_store_error
  ; "runtime_bindings_count", `Int (List.length channel_rows)
  ; "configured_bindings", `List (List.map Channel_gate_binding_store.binding_json channel_rows)
  ; "recent_audit", `List snapshot.recent_audit
  ; "updated_at", `String snapshot.updated_at
  ]
  @ (match gateway snapshot, snapshot.bot_token_present with
     | None, Some present -> [ "bot_token_present", `Bool present ]
     | Some _, (Some _ | None) | None, None -> [])
  @ (match snapshot.credential_source with
     | None -> []
     | Some src -> [ "credential_source", `String (credential_source_label src) ])
  @ (match snapshot.target_rows with
     | Channel_rows -> []
     | Stanced_rows targets -> [ "configured_targets", `List (List.map target_json targets) ]
     | Channel_and_direct_messages_rows (Ok rows) ->
       [ "configured_direct_messages", `List (List.map direct_messages_json rows)
       ; ( "workspace_id"
         , match snapshot.workspace_id with
           | Some id -> `String id
           | None -> `Null )
       ]
     | Channel_and_direct_messages_rows (Error error) ->
       [ "direct_messages_error", `String error
       ; ( "workspace_id"
         , match snapshot.workspace_id with
           | Some id -> `String id
           | None -> `Null )
       ])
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

let snapshot_status_json ~channel snapshot =
  `Assoc (("channel", `String channel) :: snapshot_fields snapshot)

let snapshot_connector_json ~connector_id ~display_name ~channel snapshot =
  `Assoc
    ([ "connector_id", `String connector_id
     ; "display_name", `String display_name
     ; "channel", `String channel
     ] @ snapshot.descriptor_details @ snapshot_fields snapshot)

(* Module-level registry: [register] runs during startup while [find]/[all]
   are also reachable from HTTP handlers and tests. Use Stdlib.Mutex because
   callers do not always have an Eio context, and keep the critical sections
   limited to Hashtbl access. *)
let registry : (string, (module S)) Hashtbl.t = Hashtbl.create 4
let registry_mu = Stdlib.Mutex.create ()

let with_registry_lock f = Stdlib.Mutex.protect registry_mu f

let register (module C : S) =
  let connector_id = C.connector_id in
  let connector = (module C : S) in
  with_registry_lock (fun () -> Hashtbl.replace registry connector_id connector)

let find name =
  with_registry_lock (fun () -> Hashtbl.find_opt registry name)

let all () =
  with_registry_lock (fun () ->
    Hashtbl.fold (fun _k v acc -> v :: acc) registry [])

let connectors_json ?(audit_limit = 10) () =
  let connectors = all () in
  let observations =
    List.map
      (fun (module C : S) ->
        let snapshot = C.snapshot ~audit_limit () in
        snapshot,
        snapshot_connector_json ~connector_id:C.connector_id
          ~display_name:C.display_name ~channel:C.channel snapshot)
      connectors
  in
  let connector_jsons = List.map snd observations in
  let active_count =
    List.fold_left
      (fun count (snapshot, _) -> if snapshot.available then count + 1 else count)
      0 observations
  in
  `Assoc
    [
      ("connectors", `List connector_jsons);
      ("total", `Int (List.length connectors));
      ("active_count", `Int active_count);
      ("generated_at",
       `String (Gate_time_util.iso8601_of_unix (Unix.gettimeofday ())));
    ]
