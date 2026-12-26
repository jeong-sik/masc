module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

(* Gate connectors: one reading of every registered connector. The field
   leaves out what the TUI never reads (audit rows, descriptor details and the
   transport counters), so each object holds only what a screen draws. *)
type gate_connector_connection = Channel_gate_connector.connection =
  | Connected
  | Connected_unavailable
  | Disconnected
  | Offline
  | Stale
[@@deriving enumerate]

let gate_connector_connection_name = function
  | Connected -> "CONNECTED"
  | Connected_unavailable -> "CONNECTED_UNAVAILABLE"
  | Disconnected -> "DISCONNECTED"
  | Offline -> "OFFLINE"
  | Stale -> "STALE"

let gate_connector_connection_typ =
  Schema.enum "GateConnectorConnectionState"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_connection_name v) ~value:v)
         all_of_gate_connector_connection)

(* Slack has no [IDENTIFYING] or [RESUMING]. *)
type gate_connector_gateway_state =
  | Ggs_disconnected
  | Ggs_awaiting_hello
  | Ggs_identifying
  | Ggs_resuming
  | Ggs_connected
  | Ggs_reconnect_pending
  | Ggs_failed
[@@deriving enumerate]

let gate_connector_gateway_state_of
    : Channel_gate_connector.gateway_state -> gate_connector_gateway_state =
  function
  | Gateway_disconnected -> Ggs_disconnected
  | Gateway_awaiting_hello -> Ggs_awaiting_hello
  | Gateway_identifying -> Ggs_identifying
  | Gateway_resuming -> Ggs_resuming
  | Gateway_connected -> Ggs_connected
  | Gateway_reconnect_pending -> Ggs_reconnect_pending
  | Gateway_failed -> Ggs_failed

let gate_connector_gateway_state_name = function
  | Ggs_disconnected -> "DISCONNECTED"
  | Ggs_awaiting_hello -> "AWAITING_HELLO"
  | Ggs_identifying -> "IDENTIFYING"
  | Ggs_resuming -> "RESUMING"
  | Ggs_connected -> "CONNECTED"
  | Ggs_reconnect_pending -> "RECONNECT_PENDING"
  | Ggs_failed -> "FAILED"

let gate_connector_gateway_state_typ =
  Schema.enum "GateConnectorGatewayState"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_gateway_state_name v) ~value:v)
         all_of_gate_connector_gateway_state)

type gate_connector_directory_phase =
  | Gdp_not_started
  | Gdp_refreshing
  | Gdp_complete
  | Gdp_partial
[@@deriving enumerate]

let gate_connector_directory_phase_of
    : Channel_gate_connector.directory_phase -> gate_connector_directory_phase =
  function
  | Directory_not_started -> Gdp_not_started
  | Directory_refreshing -> Gdp_refreshing
  | Directory_complete -> Gdp_complete
  | Directory_partial -> Gdp_partial

let gate_connector_directory_phase_name = function
  | Gdp_not_started -> "NOT_STARTED"
  | Gdp_refreshing -> "REFRESHING"
  | Gdp_complete -> "COMPLETE"
  | Gdp_partial -> "PARTIAL"

let gate_connector_directory_phase_typ =
  Schema.enum "GateConnectorDirectoryPhase"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_directory_phase_name v) ~value:v)
         all_of_gate_connector_directory_phase)

type gate_connector_target_kind =
  | Gtk_channel
  | Gtk_server
[@@deriving enumerate]

let gate_connector_target_kind_of
    : Channel_gate_connector.target_kind -> gate_connector_target_kind =
  function
  | Channel_target -> Gtk_channel
  | Server_target -> Gtk_server

let gate_connector_target_kind_name = function
  | Gtk_channel -> "CHANNEL"
  | Gtk_server -> "SERVER"

let gate_connector_target_kind_typ =
  Schema.enum "GateConnectorTargetKind"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_target_kind_name v) ~value:v)
         all_of_gate_connector_target_kind)

type gate_connector_unmentioned =
  | Gum_ignore
  | Gum_passive
  | Gum_wake
[@@deriving enumerate]

let gate_connector_unmentioned_of
    : Channel_gate_connector.unmentioned -> gate_connector_unmentioned =
  function
  | Unmentioned_ignore -> Gum_ignore
  | Unmentioned_passive -> Gum_passive
  | Unmentioned_wake -> Gum_wake

let gate_connector_unmentioned_name = function
  | Gum_ignore -> "IGNORE"
  | Gum_passive -> "PASSIVE"
  | Gum_wake -> "WAKE"

let gate_connector_unmentioned_typ =
  Schema.enum "GateConnectorUnmentioned"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_unmentioned_name v) ~value:v)
         all_of_gate_connector_unmentioned)


let gate_connector_directory_typ =
  Schema.obj "GateConnectorDirectory"
    ~fields:
      [ Schema.field "phase"
          ~typ:(Schema.non_null gate_connector_directory_phase_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (d : Channel_gate_connector.directory) ->
            gate_connector_directory_phase_of d.phase)
      ; Schema.field "botUserName"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (d : Channel_gate_connector.directory) ->
            d.bot_user_name)
      ; Schema.field "guildCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (d : Channel_gate_connector.directory) ->
            d.guild_count)
      ; Schema.field "authenticationFailed"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (d : Channel_gate_connector.directory) ->
            d.authentication_failed)
      ; Schema.field "permissionDenied"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (d : Channel_gate_connector.directory) ->
            d.permission_denied)
      ; Schema.field "errors"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (d : Channel_gate_connector.directory) -> d.errors)
      ]

type gate_connector_slack_app_phase =
  | Gsap_verifying
  | Gsap_open
  | Gsap_closed
  | Gsap_refused
[@@deriving enumerate]

let gate_connector_slack_app_phase_of :
    Channel_gate_connector.slack_app_phase -> gate_connector_slack_app_phase = function
  | Slack_app_verifying -> Gsap_verifying
  | Slack_app_open -> Gsap_open
  | Slack_app_closed -> Gsap_closed
  | Slack_app_refused -> Gsap_refused

let gate_connector_slack_app_phase_name = function
  | Gsap_verifying -> "VERIFYING"
  | Gsap_open -> "OPEN"
  | Gsap_closed -> "CLOSED"
  | Gsap_refused -> "REFUSED"

let gate_connector_slack_app_phase_typ =
  Schema.enum "GateConnectorSlackAppPhase"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_slack_app_phase_name v) ~value:v)
         all_of_gate_connector_slack_app_phase)

(* A connector writes "" for a value it has not observed yet. *)
let gate_connector_slack_app_typ =
  Schema.obj "GateConnectorSlackApp"
    ~fields:
      [ Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            row.keeper_name)
      ; Schema.field "phase"
          ~typ:(Schema.non_null gate_connector_slack_app_phase_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            gate_connector_slack_app_phase_of row.phase)
      ; Schema.field "connected"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            row.connected)
      ; Schema.field "gatewayState"
          ~typ:(Schema.non_null gate_connector_gateway_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            gate_connector_gateway_state_of row.gateway_state)
      ; Schema.field "botUserId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            Option.bind row.bot_user_id String_util.trim_nonempty)
      ; Schema.field "botName"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            Option.bind row.bot_name String_util.trim_nonempty)
      ; Schema.field "workspaceId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            Option.bind row.workspace_id String_util.trim_nonempty)
      ; Schema.field "workspaceName"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            Option.bind row.workspace_name String_util.trim_nonempty)
      ; Schema.field "error"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            Option.bind row.error String_util.trim_nonempty)
      ; Schema.field "grantedScopes"
          ~typ:(Schema.list (Schema.non_null Schema.string))
          ~args:Arg.[]
          ~resolve:(fun _ (row : Channel_gate_connector.slack_app_row) ->
            row.granted_scopes)
      ]

let gate_connector_slack_apps_typ =
  Schema.obj "GateConnectorSlackApps"
    ~fields:
      [ Schema.field "apps"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null gate_connector_slack_app_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Channel_gate_connector.slack_apps_status) ->
            s.apps)
      ; Schema.field "strayFiles"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Channel_gate_connector.slack_apps_status) ->
            s.stray_files)
      ; Schema.field "folderError"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Channel_gate_connector.slack_apps_status) ->
            Option.bind s.folder_error String_util.trim_nonempty)
      ]

type gate_connector_config_phase =
  | Gcp_enabled
  | Gcp_disabled
  | Gcp_invalid
[@@deriving enumerate]

let gate_connector_config_phase_name = function
  | Gcp_enabled -> "ENABLED"
  | Gcp_disabled -> "DISABLED"
  | Gcp_invalid -> "INVALID"

let gate_connector_config_phase_typ =
  Schema.enum "GateConnectorConfigPhase"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_config_phase_name v) ~value:v)
         all_of_gate_connector_config_phase)

let gate_connector_config_state_typ =
  Schema.obj "GateConnectorConfigState"
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null gate_connector_config_phase_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Channel_gate_connector.config_state) ->
            match s with
            | Config_enabled -> Gcp_enabled
            | Config_disabled -> Gcp_disabled
            | Config_invalid _ -> Gcp_invalid)
      ; Schema.field "reason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Channel_gate_connector.config_state) ->
            match s with
            | Config_enabled | Config_disabled -> None
            | Config_invalid reason ->
              Some
                (match String_util.trim_nonempty reason with
                 | Some trimmed -> trimmed
                 | None -> "invalid connector configuration"))
      ]

(* [configState] keeps [DISABLED] apart from [INVALID] (with reason) so
   clients do not infer configuration faults from [enabled] or token flags.
   [botTokenPresent], [lastReadyAt] and [directory] answer only for a
   connector with one bot socket; [lastReadyAt] is null until that socket has
   been ready once, and [directory] answers only for a connector that lists
   its servers. [slackApps] answers only for a connector whose sockets are
   the Keepers' own apps (Slack). *)
let gateway_bot_socket (g : Channel_gate_connector.gateway) =
  match g.sockets with
  | Bot_socket socket -> Some socket
  | Keeper_app_sockets (_ : Channel_gate_connector.slack_apps_status) -> None

let gateway_keeper_apps (g : Channel_gate_connector.gateway) =
  match g.sockets with
  | Bot_socket (_ : Channel_gate_connector.bot_socket) -> None
  | Keeper_app_sockets apps -> Some apps

let gate_connector_gateway_typ =
  Schema.obj "GateConnectorGateway"
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null gate_connector_gateway_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) ->
            gate_connector_gateway_state_of g.state)
      ; Schema.field "botTokenPresent"
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) ->
            Option.map
              (fun (socket : Channel_gate_connector.bot_socket) ->
                socket.bot_token_present)
              (gateway_bot_socket g))
      ; Schema.field "configState"
          ~typ:(Schema.non_null gate_connector_config_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) ->
            g.config_state)
      ; Schema.field "triggerPolicy"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) ->
            g.trigger_policy)
      ; Schema.field "lastReadyAt"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) ->
            Option.bind (gateway_bot_socket g)
              (fun (socket : Channel_gate_connector.bot_socket) ->
                Option.bind socket.last_ready_at String_util.trim_nonempty))
      ; Schema.field "directory"
          ~typ:gate_connector_directory_typ
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) ->
            Option.bind (gateway_bot_socket g)
              (fun (socket : Channel_gate_connector.bot_socket) ->
                socket.directory))
      ; Schema.field "slackApps"
          ~typ:gate_connector_slack_apps_typ
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) ->
            gateway_keeper_apps g)
      ; Schema.field "enabled"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (g : Channel_gate_connector.gateway) -> g.enabled)
      ]

(* [trigger] is null when the row inherits the connector's trigger policy. *)
let gate_connector_stance_typ =
  Schema.obj "GateConnectorStance"
    ~fields:
      [ Schema.field "trigger"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Channel_gate_connector.stance) -> s.trigger)
      ; Schema.field "unmentioned"
          ~typ:(Schema.non_null gate_connector_unmentioned_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Channel_gate_connector.stance) ->
            gate_connector_unmentioned_of s.unmentioned)
      ]

(* [stance] is null for the channel-only rows every connector shares. *)
let gate_connector_target_typ =
  Schema.obj "GateConnectorTarget"
    ~fields:
      [ Schema.field "kind"
          ~typ:(Schema.non_null gate_connector_target_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Channel_gate_connector.bound_target) ->
            gate_connector_target_kind_of t.kind)
      ; Schema.field "id"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Channel_gate_connector.bound_target) -> t.id)
      ; Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Channel_gate_connector.bound_target) ->
            t.keeper_name)
      ; Schema.field "stance"
          ~typ:gate_connector_stance_typ
          ~args:Arg.[]
          ~resolve:(fun _ (t : Channel_gate_connector.bound_target) ->
            t.stance)
      ]

let gate_connector_bindings_read_typ =
  Schema.obj "GateConnectorBindingsRead"
    ~fields:
      [ Schema.field "targets"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null gate_connector_target_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (targets : Channel_gate_connector.bound_target list) ->
            targets)
      ]

let gate_connector_bindings_unreadable_typ =
  Schema.obj "GateConnectorBindingsUnreadable"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reason : string) -> reason)
      ]

let gate_connector_bindings_typ :
    (Graphql_request_context.ctx, [ `GateConnectorBindings ]) Schema.abstract_typ =
  Schema.union "GateConnectorBindings"

let gate_connector_bindings_as_read =
  Schema.add_type gate_connector_bindings_typ gate_connector_bindings_read_typ

let gate_connector_bindings_as_unreadable =
  Schema.add_type gate_connector_bindings_typ
    gate_connector_bindings_unreadable_typ

type gate_connector_binding_shape =
  | Gcbs_channel_only
  | Gcbs_stanced_targets
[@@deriving enumerate]

let gate_connector_binding_shape_name = function
  | Gcbs_channel_only -> "CHANNEL_ONLY"
  | Gcbs_stanced_targets -> "STANCED_TARGETS"

let gate_connector_binding_shape_of :
    Channel_gate_connector.target_rows -> gate_connector_binding_shape =
  function
  | Channel_rows -> Gcbs_channel_only
  | Stanced_rows _ -> Gcbs_stanced_targets

let gate_connector_binding_shape_typ =
  Schema.enum "GateConnectorBindingShape"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_binding_shape_name v) ~value:v)
         all_of_gate_connector_binding_shape)

type gate_connector_credential_source =
  | Gccs_file
  | Gccs_env
  | Gccs_none
[@@deriving enumerate]

let gate_connector_credential_source_name = function
  | Gccs_file -> "FILE"
  | Gccs_env -> "ENV"
  | Gccs_none -> "NONE"

let gate_connector_credential_source_of :
    Channel_gate_connector.credential_source -> gate_connector_credential_source =
  function
  | Credential_file -> Gccs_file
  | Credential_env -> Gccs_env
  | Credential_none -> Gccs_none

let gate_connector_credential_source_typ =
  Schema.enum "GateConnectorCredentialSource"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_credential_source_name v) ~value:v)
         all_of_gate_connector_credential_source)

let gate_connector_imessage_config_typ =
  Schema.obj "GateConnectorImessageConfig"
    ~fields:
      [ Schema.field "replyMode"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (cfg : Channel_gate_connector.imessage_config) ->
            cfg.reply_mode)
      ; Schema.field "pollIntervalSec"
          ~doc:"Null when the setting is refused; the connector does not start then."
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (cfg : Channel_gate_connector.imessage_config) ->
            (cfg.poll_interval_sec :> float option))
      ; Schema.field "chatDbPath"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (cfg : Channel_gate_connector.imessage_config) ->
            cfg.chat_db_path)
      ; Schema.field "selfChatGuid"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (cfg : Channel_gate_connector.imessage_config) ->
            cfg.self_chat_guid)
      ; Schema.field "selfChatGuidConfigured"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (cfg : Channel_gate_connector.imessage_config) ->
            cfg.self_chat_guid_configured)
      ; Schema.field "cursorPath"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (cfg : Channel_gate_connector.imessage_config) ->
            cfg.cursor_path)
      ]

type gate_connector_imessage_poll_state =
  | Gcips_not_started
  | Gcips_polling
  | Gcips_degraded
[@@deriving enumerate]

let gate_connector_imessage_poll_state_name = function
  | Gcips_not_started -> "NOT_STARTED"
  | Gcips_polling -> "POLLING"
  | Gcips_degraded -> "DEGRADED"

let gate_connector_imessage_poll_state_of :
    Channel_gate_connector.imessage_poll_state ->
    gate_connector_imessage_poll_state = function
  | Imessage_not_started -> Gcips_not_started
  | Imessage_polling -> Gcips_polling
  | Imessage_degraded -> Gcips_degraded

let gate_connector_imessage_poll_state_typ =
  Schema.enum "GateConnectorImessagePollState"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (gate_connector_imessage_poll_state_name v)
             ~value:v)
         all_of_gate_connector_imessage_poll_state)

type gate_connector_imessage_reply_mode =
  | Gcirm_self_chat
  | Gcirm_source_chat
[@@deriving enumerate]

let gate_connector_imessage_reply_mode_name = function
  | Gcirm_self_chat -> "SELF_CHAT"
  | Gcirm_source_chat -> "SOURCE_CHAT"

let gate_connector_imessage_reply_mode_of :
    Channel_gate_connector.imessage_reply_mode ->
    gate_connector_imessage_reply_mode = function
  | Imessage_self_chat -> Gcirm_self_chat
  | Imessage_source_chat -> Gcirm_source_chat

let gate_connector_imessage_reply_mode_typ =
  Schema.enum "GateConnectorImessageReplyMode"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (gate_connector_imessage_reply_mode_name v)
             ~value:v)
         all_of_gate_connector_imessage_reply_mode)

type gate_connector_imessage_self_chat_state =
  | Gciscs_not_looked_up
  | Gciscs_known
  | Gciscs_absent
  | Gciscs_unreadable
[@@deriving enumerate]

let gate_connector_imessage_self_chat_state_name = function
  | Gciscs_not_looked_up -> "NOT_LOOKED_UP"
  | Gciscs_known -> "KNOWN"
  | Gciscs_absent -> "ABSENT"
  | Gciscs_unreadable -> "UNREADABLE"

let gate_connector_imessage_self_chat_state_typ =
  Schema.enum "GateConnectorImessageSelfChatState"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (gate_connector_imessage_self_chat_state_name v)
             ~value:v)
         all_of_gate_connector_imessage_self_chat_state)

let gate_connector_imessage_self_chat_typ =
  Schema.obj "GateConnectorImessageSelfChat"
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null gate_connector_imessage_self_chat_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (chat : Channel_gate_connector.imessage_self_chat) ->
            match chat with
            | Self_chat_not_looked_up -> Gciscs_not_looked_up
            | Self_chat_known -> Gciscs_known
            | Self_chat_absent -> Gciscs_absent
            | Self_chat_unreadable _ -> Gciscs_unreadable)
      ; Schema.field "reason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (chat : Channel_gate_connector.imessage_self_chat) ->
            match chat with
            | Self_chat_not_looked_up | Self_chat_known | Self_chat_absent -> None
            | Self_chat_unreadable reason -> Some reason)
      ]

let gate_connector_imessage_status_typ =
  Schema.obj "GateConnectorImessageStatus"
    ~fields:
      [ Schema.field "pollState"
          ~typ:(Schema.non_null gate_connector_imessage_poll_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (im : Channel_gate_connector.imessage_status) ->
            gate_connector_imessage_poll_state_of im.poll_state)
      ; Schema.field "replyMode"
          ~typ:(Schema.non_null gate_connector_imessage_reply_mode_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (im : Channel_gate_connector.imessage_status) ->
            gate_connector_imessage_reply_mode_of im.reply_mode)
      ; Schema.field "selfChat"
          ~typ:(Schema.non_null gate_connector_imessage_self_chat_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (im : Channel_gate_connector.imessage_status) ->
            im.self_chat)
      ; Schema.field "cursorRowid"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (im : Channel_gate_connector.imessage_status) ->
            im.cursor_rowid)
      ; Schema.field "chatDbReadable"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (im : Channel_gate_connector.imessage_status) ->
            im.chat_db_readable)
      ]

(* [bindings] and [bindingShape] are null for a connector that keeps no
   binding rows (Slack: each Keeper speaks through its own app). *)
let gate_connector_typ =
  Schema.obj "GateConnector"
    ~fields:
      [ Schema.field "connectorId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Channel_gate_connector.reading) -> r.connector_id)
      ; Schema.field "displayName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Channel_gate_connector.reading) -> r.display_name)
      ; Schema.field "connection"
          ~typ:(Schema.non_null gate_connector_connection_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Channel_gate_connector.reading) ->
            Channel_gate_connector.connection
              ~available:r.snapshot.available
              ~connected:r.snapshot.connected
              ~stale:r.snapshot.stale)
      ; Schema.field "error"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Channel_gate_connector.reading) ->
            String_util.trim_nonempty r.snapshot.error)
      ; Schema.field
          ~doc:
            "The connector's binding rows; null for a connector that keeps \
             none (Slack reaches each Keeper through that Keeper's own app)."
          "bindings"
          ~typ:gate_connector_bindings_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Channel_gate_connector.reading) ->
            Option.map
              (fun rows ->
                match Channel_gate_connector.bindings rows with
                | Bindings_read targets -> gate_connector_bindings_as_read targets
                | Bindings_unreadable reason ->
                    gate_connector_bindings_as_unreadable reason)
              r.rows)
      ; Schema.field "gateway"
          ~typ:gate_connector_gateway_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Channel_gate_connector.reading) -> Channel_gate_connector.gateway r.snapshot)
      ; Schema.field "channel"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Channel_gate_connector.reading) -> r.channel)
      ; Schema.field "connected"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Channel_gate_connector.reading) -> r.snapshot.connected)
      ; Schema.field "enabled"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Channel_gate_connector.reading) ->
            Channel_gate_connector.enabled r.snapshot)
      ; Schema.field "configState"
          ~typ:(Schema.non_null gate_connector_config_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Channel_gate_connector.reading) ->
            Channel_gate_connector.config_state r.snapshot)
      ; Schema.field "botTokenPresent"
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (r : Channel_gate_connector.reading) ->
            r.snapshot.bot_token_present)
      ; Schema.field "credentialSource"
          ~typ:gate_connector_credential_source_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Channel_gate_connector.reading) ->
            Option.map gate_connector_credential_source_of
              r.snapshot.credential_source)
      ; Schema.field
          ~doc:"The shape of the binding rows; null when [bindings] is null."
          "bindingShape"
          ~typ:gate_connector_binding_shape_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Channel_gate_connector.reading) ->
            Option.map
              (fun (rows : Channel_gate_connector.rows) ->
                gate_connector_binding_shape_of rows.target_rows)
              r.rows)
      ; Schema.field "imessageConfig"
          ~typ:gate_connector_imessage_config_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Channel_gate_connector.reading) ->
            r.snapshot.imessage_config)
      ; Schema.field "imessage"
          ~typ:gate_connector_imessage_status_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Channel_gate_connector.reading) -> r.snapshot.imessage)
      ]

(* The field does not return the audit rows. One is the smallest read the
   REST route allows. *)
let gate_connector_audit_limit = 1

(* The names a connector has seen for its channels, servers and people. The
   route also takes [role]; it answers no such scope, so the schema has none. *)
type gate_connector_name_scope =
  | Gns_channel
  | Gns_server
  | Gns_person
[@@deriving enumerate]

let gate_connector_name_scope_name = function
  | Gns_channel -> "CHANNEL"
  | Gns_server -> "SERVER"
  | Gns_person -> "PERSON"

let keeper_scope_of_gate_connector_name_scope = function
  | Gns_channel -> Keeper_connector_names.Channel
  | Gns_server -> Keeper_connector_names.Server
  | Gns_person -> Keeper_connector_names.Person

let gate_connector_name_scope_typ =
  Schema.enum "GateConnectorNameScope"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_name_scope_name v) ~value:v)
         all_of_gate_connector_name_scope)

let gate_connector_name_scope_arg_typ =
  Arg.enum "GateConnectorNameScope"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (gate_connector_name_scope_name v) ~value:v)
         all_of_gate_connector_name_scope)

type gate_connector_names_row =
  { gcn_connector_id : string
  ; gcn_scope : gate_connector_name_scope
  ; gcn_after_id : string option
  ; gcn_page : Keeper_connector_names.page
  }

let gate_connector_name_mapping_typ =
  Schema.obj "GateConnectorNameMapping"
    ~fields:
      [ Schema.field "id"
          ~doc:
            "Directory key in gateConnectorNames. Slack CHANNEL keys encode \
             [installation workspace ID, channel ID] and Slack PERSON keys encode \
             [user workspace ID, user ID] as JSON strings. Historic bare keys have no workspace. \
             In gateSlackAppChannels this field is the Slack channel ID itself."
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((id, _name) : string * string) -> id)
      ; Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_id, name) : string * string) -> name)
      ]

let gate_connector_names_typ =
  Schema.obj "GateConnectorNames"
    ~fields:
      [ Schema.field "connectorId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_names_row) -> r.gcn_connector_id)
      ; Schema.field "total"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_names_row) -> r.gcn_page.total)
      ; Schema.field "hasMore"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_names_row) ->
            r.gcn_page.has_more)
      ; Schema.field "mappings"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null gate_connector_name_mapping_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_names_row) ->
            r.gcn_page.mappings)
      ; Schema.field "scope"
          ~typ:(Schema.non_null gate_connector_name_scope_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_names_row) -> r.gcn_scope)
      ; Schema.field "afterId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_names_row) -> r.gcn_after_id)
      ; Schema.field "nextAfterId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : gate_connector_names_row) ->
            r.gcn_page.next_after_id)
      ]
