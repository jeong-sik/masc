(* Channel_gate_slack_state — Slack in-process connector state.

   Implements {!Channel_gate_connector.S} so it can be registered at server
   startup via [Channel_gate_connector.register (module Channel_gate_slack_state)].

   The in-process Slack gateway ({!Slack_socket_client}) is the
   only Slack transport. Mirrors
   {!Channel_gate_discord_state} but is simpler — no threads (Slack threads
   share the parent channel id; a [thread_ts] is not a separate channel), no
   typing indicator (Slack's is a separate Web API we don't surface yet). *)

module Store = Channel_gate_binding_store

type binding = Store.binding = {
  channel_id : string;
  keeper_name : string;
}

let connector_id = Gate_connector_announce.slack
let display_name = "Slack"
let channel = "slack"

(* Slack has no Discord-style guilds; the bot token authorizes per-workspace.
   Path resolvers read an env override, else fall back to the default. *)
let slack_path ~env_var ~filename () =
  match Env_config_core.raw_value_opt env_var |> Env_config_core.trim_opt with
  | Some path -> Env_config_core.resolve_against_base_path path
  | None ->
    Filename.concat
      (Common.connector_state_dir_of_base
         ~base_path:(Env_config_core.base_path ()) Common.Connector_slack)
      filename

let binding_store_path () =
  slack_path ~env_var:"MASC_SLACK_BINDING_STORE_PATH"
    ~filename:Common.connector_bindings_filename ()

let binding_audit_path () =
  slack_path ~env_var:"MASC_SLACK_BINDING_AUDIT_PATH"
    ~filename:Common.connector_binding_audit_filename ()

(* Slack has no guild concept, so audit events omit guild_id. *)
let binding_store =
  Store.create ~connector_id
    ~binding_store_path ~binding_store_read_path:binding_store_path
    ~binding_audit_path ~binding_audit_read_path:binding_audit_path
    ~guild_id_field:Store.Omit

(* Direct-message rows have their own file and lock; the audit log is the
   channel bindings' one, so an operator reads every Slack binding change in
   one place. The file is not overridable: no test or deployment needs it
   anywhere but beside the channel bindings' default. *)
let direct_messages_path () =
  Filename.concat
    (Common.connector_state_dir_of_base
       ~base_path:(Env_config_core.base_path ()) Common.Connector_slack)
    Channel_gate_slack_dm_binding.filename

let direct_messages_store =
  Store.create ~connector_id
    ~binding_store_path:direct_messages_path
    ~binding_store_read_path:direct_messages_path
    ~binding_audit_path ~binding_audit_read_path:binding_audit_path
    ~guild_id_field:Store.Omit

let read_bindings_result () = Store.read_bindings_result binding_store
let read_recent_audit ~limit = Store.read_recent_audit binding_store ~limit

(* The one definition of "the transport is live", used both by [status_json]
   and by the [Channel_gate_connector.S] registry export [connected]. Startup
   and binding-store health are not part of it; they have their own fields
   ([error], [binding_store_read_ok]) and their own effect on [available]. It
   takes the state rather than reading it, so a status reading that already
   holds the state does not read it again. *)
let gateway_connected = function
  | Slack_gateway_state.Connected -> true
  | Disconnected | Awaiting_hello | Reconnect_pending _ | Failed _ -> false

(* Outbound REST callers read the bot token (xoxb-...) themselves and pass it to
   {!Slack_rest_client}. The app token (xapp-...) is read only by
   {!Slack_socket_client} for apps.connections.open. Both resolve
   through the config boundary ({!Env_config_slack}) so the token env names
   ([SLACK_BOT_TOKEN] / [SLACK_APP_TOKEN]) are defined in exactly one place and
   cannot drift between this state module and the gateway. *)
let bot_token_opt = Env_config_slack.bot_token_opt
let app_token_opt = Env_config_slack.app_token_opt

(* Why the connector cannot do its job, as a closed sum. Slack needs both
   credentials and they fail differently: without SLACK_APP_TOKEN the Socket
   Mode gateway never starts, and without SLACK_BOT_TOKEN it starts and
   receives but every reply fails for want of a bot token.
   A connector that cannot answer is not available, so both are part of the
   verdict. [Connector_unavailable] carries the config boundary's own
   operator-facing reason (disabled, or an invalid [slack] section); the
   tokens are suppressed in that state, so it is checked first. *)
type credential_error =
  | Connector_unavailable of string
  | Missing_app_token
  | Missing_bot_token

let credential_error_message = function
  | Connector_unavailable reason -> reason
  | Missing_app_token -> "SLACK_APP_TOKEN is unset or empty"
  | Missing_bot_token ->
    "SLACK_BOT_TOKEN is unset or empty: inbound connects but every outbound \
     chat.postMessage fails"

(* The shared app's credentials. Neither token set means the server does
   not use the shared app (it may run Keeper apps only): that is a state to
   show, not an error to report. Only one of the two tokens set is an
   error, because the operator started configuring the shared app. *)
type credentials =
  | Shared_app_unused
  | Credentials_ready
  | Credential_error of credential_error

let credentials_of_presence ~app_present ~bot_present =
  match Env_config_slack.unavailable_reason () with
  | Some reason -> Credential_error (Connector_unavailable reason)
  | None -> (
    match app_present, bot_present with
    | false, false -> Shared_app_unused
    | false, true -> Credential_error Missing_app_token
    | true, false -> Credential_error Missing_bot_token
    | true, true -> Credentials_ready)

let credentials_of_tokens ~app_token ~bot_token =
  credentials_of_presence
    ~app_present:(Option.is_some app_token)
    ~bot_present:(Option.is_some bot_token)

let gateway_state_of = function
  | Slack_gateway_state.Disconnected -> Channel_gate_connector.Gateway_disconnected
  | Awaiting_hello -> Gateway_awaiting_hello
  | Connected -> Gateway_connected
  | Reconnect_pending _ -> Gateway_reconnect_pending
  | Failed _ -> Gateway_failed

(* Bot identity. Slack has no READY dispatch; the gateway calls [record_ready]
   once [auth.test] has returned the bot user id. *)
type ready_info = Channel_gate_connector.ready_info

(* What the shared app's gateway learned lives in its {!Slack_apps} entry,
   next to the connection state the socket loop writes there. The setters
   announce changes, since the connector's availability, error, bot and
   workspace are drawn from them (RFC-0480 §3.4). *)
let shared () = Slack_apps.find Slack_app.Shared

let publish_startup_error next = Slack_apps.set_startup_error Slack_app.Shared next

let record_startup_error message = publish_startup_error (Some message)
let clear_startup_error () = publish_startup_error None

let record_ready ~bot_user_id =
  Slack_apps.set_ready Slack_app.Shared
    { Channel_gate_connector.ready_bot_user_id = bot_user_id
    ; (* NDT-OK: ready wall-clock is operator-facing telemetry only. *)
      ready_at = Gate_time_util.iso8601_of_unix (Unix.gettimeofday ())
    }

let publish_workspace_id next = Slack_apps.set_workspace_id Slack_app.Shared next

let record_workspace_id value =
  let value = String.trim value in
  if not (String.equal value "") then publish_workspace_id (Some value)

let clear_workspace_id () = publish_workspace_id None

(* One reading of the connector, rendered by [status_json] and
   [connector_json] alike so the two views cannot disagree. Values computed
   from other fields ([connected] from [gateway_state], [pid] from
   [available]) are computed at render time, not stored beside their source. *)
type status = {
  gateway_state : Slack_gateway_state.connection_state;
  trigger_policy : Slack_gateway_state.trigger_policy;
  available : bool;
  connected : bool;
  error : string;
  binding_store_path : string;
  audit_path : string;
  binding_read : (binding list, string) result;
  direct_messages_read :
    (Channel_gate_connector.direct_messages_row list, string) result;
  workspace_id : string option;
  recent_audit : Yojson.Safe.t list;
  bot_token_present : bool;
  app_token_present : bool;
  enabled : bool;
  config_state : Channel_gate_connector.config_state;
  credential_source : Env_config_slack.credential_source;
  updated_at : string;
  last_ready : ready_info option;
  slack_apps : Channel_gate_connector.slack_apps_status;
}

let shared_app_row ~app ~shared_opened ~credentials
    ~startup_error : Channel_gate_connector.slack_app_row =
  let connected = gateway_connected app.Slack_apps.connection in
  let phase, error =
    match startup_error with
    | Some message -> Channel_gate_connector.Slack_app_closed, Some message
    | None -> (
      match credentials with
      | Credential_error (Connector_unavailable _ as err) ->
        Channel_gate_connector.Slack_app_not_configured,
        Some (credential_error_message err)
      | Shared_app_unused -> Channel_gate_connector.Slack_app_not_configured, None
      | Credential_error ((Missing_app_token | Missing_bot_token) as err) ->
        Channel_gate_connector.Slack_app_refused,
        Some (credential_error_message err)
      | Credentials_ready -> (
        match app.Slack_apps.connection with
        | Slack_gateway_state.Failed reason ->
          Channel_gate_connector.Slack_app_closed,
          Some (Slack_app.close_reason_to_string reason)
        | Slack_gateway_state.Connected ->
          Channel_gate_connector.Slack_app_open, None
        | Slack_gateway_state.Awaiting_hello
        | Slack_gateway_state.Reconnect_pending _ when shared_opened ->
          Channel_gate_connector.Slack_app_open, None
        | Slack_gateway_state.Disconnected
        | Slack_gateway_state.Awaiting_hello ->
          Channel_gate_connector.Slack_app_verifying, None
        | Slack_gateway_state.Reconnect_pending { reason; _ } ->
          let error =
            if String.equal (String.trim reason) "" then None else Some reason
          in
          Channel_gate_connector.Slack_app_verifying, error))
  in
  { Channel_gate_connector.app_kind = Channel_gate_connector.Slack_app_shared
  ; keeper_name = None
  ; phase
  ; connected
  ; gateway_state = gateway_state_of app.Slack_apps.connection
  ; bot_user_id =
      Option.map
        (fun (ready : ready_info) -> ready.Channel_gate_connector.ready_bot_user_id)
        app.Slack_apps.ready
  ; bot_name = None
  ; workspace_id = app.Slack_apps.workspace_id
  ; workspace_name = None
  ; error
  ; remaining_channels = []
  ; remaining_direct_messages = []
  }

let keeper_app_row (k : Slack_apps.keeper_app_snapshot) :
    Channel_gate_connector.slack_app_row =
  match k.entry with
  | Slack_app.Started Slack_app.Verifying ->
    let error =
      match k.gateway_state with
      | Slack_gateway_state.Reconnect_pending { reason; _ } ->
        if String.equal (String.trim reason) "" then None else Some reason
      | Slack_gateway_state.Failed reason ->
        Some (Slack_app.close_reason_to_string reason)
      | Slack_gateway_state.Disconnected
      | Slack_gateway_state.Awaiting_hello
      | Slack_gateway_state.Connected ->
        None
    in
    { Channel_gate_connector.app_kind = Channel_gate_connector.Slack_app_keeper
    ; keeper_name = Some k.keeper_name
    ; phase = Channel_gate_connector.Slack_app_verifying
    ; connected = false
    ; gateway_state = gateway_state_of k.gateway_state
    ; bot_user_id = None
    ; bot_name = None
    ; workspace_id = k.workspace_id
    ; workspace_name = None
    ; error
    ; remaining_channels = []
    ; remaining_direct_messages = []
    }
  | Slack_app.Started (Slack_app.Open { bot; connected }) ->
    { Channel_gate_connector.app_kind = Channel_gate_connector.Slack_app_keeper
    ; keeper_name = Some k.keeper_name
    ; phase = Channel_gate_connector.Slack_app_open
    ; connected
    ; gateway_state = gateway_state_of k.gateway_state
    ; bot_user_id = Some bot.Slack_app.bot_user_id
    ; bot_name = bot.Slack_app.bot_name
    ; workspace_id = Some bot.Slack_app.team_id
    ; workspace_name = bot.Slack_app.team_name
    ; error = None
    ; remaining_channels = []
    ; remaining_direct_messages = []
    }
  | Slack_app.Started (Slack_app.Closed reason) ->
    { Channel_gate_connector.app_kind = Channel_gate_connector.Slack_app_keeper
    ; keeper_name = Some k.keeper_name
    ; phase = Channel_gate_connector.Slack_app_closed
    ; connected = false
    ; gateway_state = Channel_gate_connector.Gateway_failed
    ; bot_user_id = None
    ; bot_name = None
    ; workspace_id = k.workspace_id
    ; workspace_name = None
    ; error = Some (Slack_app.close_reason_to_string reason)
    ; remaining_channels = []
    ; remaining_direct_messages = []
    }
  | Slack_app.Not_started
      (Slack_app.Rows_remain { channels; direct_messages } as reason) ->
    { Channel_gate_connector.app_kind = Channel_gate_connector.Slack_app_keeper
    ; keeper_name = Some k.keeper_name
    ; phase = Channel_gate_connector.Slack_app_rows_remain
    ; connected = false
    ; gateway_state = Channel_gate_connector.Gateway_disconnected
    ; bot_user_id = None
    ; bot_name = None
    ; workspace_id = None
    ; workspace_name = None
    ; error = Some (Slack_app.not_started_to_string reason)
    ; remaining_channels = channels
    ; remaining_direct_messages = direct_messages
    }
  | Slack_app.Not_started (Slack_app.Refused _ as reason) ->
    { Channel_gate_connector.app_kind = Channel_gate_connector.Slack_app_keeper
    ; keeper_name = Some k.keeper_name
    ; phase = Channel_gate_connector.Slack_app_refused
    ; connected = false
    ; gateway_state = Channel_gate_connector.Gateway_disconnected
    ; bot_user_id = None
    ; bot_name = None
    ; workspace_id = None
    ; workspace_name = None
    ; error = Some (Slack_app.not_started_to_string reason)
    ; remaining_channels = []
    ; remaining_direct_messages = []
    }

let read_status ~audit_limit =
  (* One atomic snapshot of the app table, so the shared app and every
     Keeper app come from the same moment (RFC a-keeper-has-its-own-slack-app
     §3.9). *)
  let apps_snap = Slack_apps.snapshot () in
  let app = apps_snap.shared in
  let gateway_state = app.connection in
  let startup_error = app.startup_error in
  let bot_present = Option.is_some (bot_token_opt ()) in
  let app_present = Option.is_some (app_token_opt ()) in
  let startup_ok = Option.is_none startup_error in
  let binding_read =
    read_bindings_result () |> Result.map_error Store.binding_store_error_to_string
  in
  let binding_store_read_ok = Result.is_ok binding_read in
  let binding_error =
    match binding_read with Ok _ -> None | Error error -> Some error
  in
  (* An unreadable direct-messages file refuses only direct messages that no
     channel row names; channel traffic still flows, so it is named in [error]
     without taking [available] down. *)
  let direct_messages_read =
    match Channel_gate_slack_dm_binding.read direct_messages_store with
    | Ok rows ->
      Ok
        (List.map
           (fun (row : Channel_gate_slack_dm_binding.row) ->
             { Channel_gate_connector.dm_team_id = row.team_id
             ; dm_keeper_name = row.keeper_name
             })
           rows)
    | Error error ->
      Error ("direct messages: " ^ Store.binding_store_error_to_string error)
  in
  let direct_messages_error =
    match direct_messages_read with Ok _ -> None | Error error -> Some error
  in
  let credentials = credentials_of_presence ~app_present ~bot_present in
  let has_open_keeper_app =
    List.exists
      (fun (k : Slack_apps.keeper_app_snapshot) ->
         match k.entry with
         | Slack_app.Started (Slack_app.Open _) -> true
         | Slack_app.Started (Slack_app.Verifying | Slack_app.Closed _)
         | Slack_app.Not_started _ ->
           false)
      apps_snap.keepers
  in
  let has_connected_keeper_app =
    List.exists
      (fun (k : Slack_apps.keeper_app_snapshot) ->
         match k.entry with
         | Slack_app.Started (Slack_app.Open { connected = true; _ }) -> true
         | Slack_app.Started
             (Slack_app.Open { connected = false; _ } | Slack_app.Verifying | Slack_app.Closed _)
         | Slack_app.Not_started _ ->
           false)
      apps_snap.keepers
  in
  let connector_state = Env_config_slack.connector_state () in
  let connector_enabled =
    match connector_state with
    | Env_config_slack.Enabled -> true
    | Env_config_slack.Disabled | Env_config_slack.Invalid_configuration _ -> false
  in
  let config_state =
    match startup_error, connector_state with
    | Some detail, _ -> Channel_gate_connector.Config_invalid detail
    | None, Env_config_slack.Invalid_configuration detail ->
      Channel_gate_connector.Config_invalid detail
    | None, Env_config_slack.Disabled -> Channel_gate_connector.Config_disabled
    | None, Env_config_slack.Enabled -> Channel_gate_connector.Config_enabled
  in
  let shared_ready = app_present && bot_present && binding_store_read_ok in
  let available =
    connector_enabled && startup_ok && (shared_ready || has_open_keeper_app)
  in
  let connected = gateway_connected gateway_state || has_connected_keeper_app in
  let slack_apps : Channel_gate_connector.slack_apps_status =
    { apps =
        shared_app_row ~app ~shared_opened:apps_snap.shared_opened
          ~credentials ~startup_error
        :: List.map keeper_app_row apps_snap.keepers
    ; stray_files = apps_snap.stray_files
    ; folder_error = apps_snap.folder_unread
    }
  in
  (* NDT-OK: status_json is a dashboard observation boundary; this timestamp
     reports gateway freshness and is not used for control flow. *)
  let updated_at = Gate_time_util.iso8601_of_unix (Unix.gettimeofday ()) in
  (* A recorded startup error is why the shared gateway is not running; the
     rest of the shared app's reasons are downstream of it, so it stands
     alone for that app. A shared app with neither token is not in use, which
     reports nothing, with or without Keeper apps (RFC
     a-keeper-has-its-own-slack-app §3.9). *)
  let shared_credential_reason =
    match credentials with
    | Credential_error err -> Some (credential_error_message err)
    | Shared_app_unused | Credentials_ready -> None
  in
  let shared_reasons =
    match startup_error with
    | Some message -> [ message ]
    | None ->
      [ binding_error
      ; direct_messages_error
      ; (match gateway_state with
         | Failed reason -> Some (Slack_app.close_reason_to_string reason)
         | Disconnected | Awaiting_hello | Connected | Reconnect_pending _ ->
           None)
      ; shared_credential_reason
      ]
      |> List.filter_map Fun.id
  in
  let error = String.concat "; " (shared_reasons @ apps_snap.problems) in
  let recent_audit = read_recent_audit ~limit:audit_limit in
  {
    gateway_state;
    trigger_policy = Runtime_params.get Connector_trigger_params.slack;
    available;
    connected;
    error;
    binding_store_path = binding_store_path ();
    audit_path = binding_audit_path ();
    binding_read;
    direct_messages_read;
    workspace_id = app.workspace_id;
    recent_audit;
    bot_token_present = bot_present;
    app_token_present = app_present;
    enabled = connector_enabled;
    config_state;
    credential_source = Env_config_slack.shared_credential_source ();
    updated_at;
    last_ready = app.ready;
    slack_apps;
  }

let credential_source_of :
    Env_config_slack.credential_source -> Channel_gate_connector.credential_source =
  function
  | `File -> Credential_file
  | `Env -> Credential_env
  | `None -> Credential_none

let snapshot_of_status (status : status) : Channel_gate_connector.snapshot =
  { available = status.available
  ; connected = status.connected
  ; stale = false
  ; error = status.error
  ; binding_read = status.binding_read
  ; target_rows =
      Channel_gate_connector.Channel_and_direct_messages_rows status.direct_messages_read
  ; binding_store_path = status.binding_store_path
  ; audit_path = status.audit_path
  ; recent_audit = status.recent_audit
  ; updated_at = status.updated_at
  ; bot_token_present = Some status.bot_token_present
  ; credential_source = Some (credential_source_of status.credential_source)
  ; workspace_id = status.workspace_id
  ; imessage = None
  ; imessage_config = None
  ; runtime =
      Channel_gate_connector.Gateway
        { state = gateway_state_of status.gateway_state
        ; bot_token_present = status.bot_token_present
        ; app_token_present = Some status.app_token_present
        ; enabled = status.enabled
        ; config_state = status.config_state
        ; trigger_policy =
            Slack_gateway_state.trigger_policy_to_string status.trigger_policy
        ; last_ready_at =
            Option.map
              (fun (ready : ready_info) -> ready.ready_at)
              status.last_ready
        ; directory = None
        ; slack_apps = Some status.slack_apps
        }
  ; details =
      [ "capabilities", Channel_gate_connector_capability.all_json
      ; "status_source", `String "in_process_gateway"
      ; "bot_user_id", `String (match status.last_ready with Some r -> r.ready_bot_user_id | None -> "")
      ; "pid", `Int (if status.available then Unix.getpid () else 0)
      ]
  ; descriptor_details = []
  }

let snapshot ?(audit_limit = 10) () =
  snapshot_of_status (read_status ~audit_limit)

let status_json ?audit_limit () =
  Channel_gate_connector.snapshot_status_json ~channel (snapshot ?audit_limit ())

let connector_json ?audit_limit () =
  Channel_gate_connector.snapshot_connector_json ~connector_id ~display_name ~channel
    (snapshot ?audit_limit ())

let bind ~channel_id ~keeper_name ~actor_name =
  Store.bind binding_store ~channel_id ~keeper_name ~actor_name
  |> Result.map_error Store.mutation_error_to_string
  |> Result.map (fun () -> status_json ())

let unbind_internal ?expected_keeper_name ~channel_id ~actor_name () =
  Store.unbind binding_store ?expected_keeper_name ~channel_id ~actor_name ()
  |> Result.map_error Store.mutation_error_to_string
  |> Result.map (fun () -> status_json ())

let unbind ~channel_id ~actor_name =
  unbind_internal ~channel_id ~actor_name ()

let unbind_if_keeper ~channel_id ~expected_keeper_name ~actor_name =
  unbind_internal ~expected_keeper_name ~channel_id ~actor_name ()

(* ---- In-process gateway support ---- *)

type binding_match =
  | Channel_binding of { bound_channel_id : string }
  | Direct_messages_binding of { team_id : string }
  | Keeper_app_binding of { team_id : string }

type keeper_binding_resolution = {
  keeper_name : string;
  incoming_channel_id : string;
  matched : binding_match;
}

let direct_messages_keeper ~incoming_channel_id ~team_id =
  match Channel_gate_slack_dm_binding.read direct_messages_store with
  | Error error -> Error error
  | Ok rows ->
    Ok
      (Option.map
         (fun (row : Channel_gate_slack_dm_binding.row) ->
            { keeper_name = row.keeper_name
            ; incoming_channel_id
            ; matched = Direct_messages_binding { team_id = row.team_id } })
         (Channel_gate_slack_dm_binding.find rows ~team_id))

(* Slack threads share the parent channel id (a thread_ts is a message
   timestamp, not a channel), so a channel row is a single exact lookup — no
   thread→parent fallback like Discord. The channel's own row comes first; a
   direct message no channel row names falls to its workspace's
   direct-messages row. Whether a message is direct comes from the event's
   [channel_type], never from the shape of its channel id. *)
let channel_row_else_direct_messages ~channel_id ~direct_messages_team_id =
  let normalized = String.trim channel_id in
  if String.equal normalized "" then Ok None
  else
    match read_bindings_result () with
    | Error error -> Error error
    | Ok candidates -> (
      match
        Store.find_binding_by_channel_id candidates ~channel_id:normalized
      with
      | Some b ->
        Ok
          (Some
             { keeper_name = b.keeper_name
             ; incoming_channel_id = normalized
             ; matched = Channel_binding { bound_channel_id = b.channel_id } })
      | None -> (
        match direct_messages_team_id with
        | Some team_id ->
          direct_messages_keeper ~incoming_channel_id:normalized ~team_id
        | None -> Ok None))

let resolve_keeper_result ~channel_id ~conversation ~team_id =
  let direct_messages_team_id =
    match conversation, team_id with
    | Some Slack_gateway_state.Direct_message, Some team_id -> Some team_id
    | Some Slack_gateway_state.Direct_message, None
    | ( ( None
        | Some
            ( Slack_gateway_state.Public_channel
            | Slack_gateway_state.Private_channel
            | Slack_gateway_state.Group_direct_message
            | Slack_gateway_state.App_home_messages ) )
      , (Some _ | None) ) ->
      None
  in
  channel_row_else_direct_messages ~channel_id ~direct_messages_team_id

let resolve_session_keeper_result ~channel_id ~team_id =
  channel_row_else_direct_messages ~channel_id ~direct_messages_team_id:team_id

let bind_direct_messages ~team_id ~keeper_name ~actor_name =
  Channel_gate_slack_dm_binding.bind direct_messages_store ~team_id ~keeper_name
    ~actor_name
  |> Result.map_error Store.mutation_error_to_string
  |> Result.map (fun () -> status_json ())

let unbind_direct_messages ?expected_keeper_name ~team_id ~actor_name () =
  Channel_gate_slack_dm_binding.unbind direct_messages_store ?expected_keeper_name
    ~team_id ~actor_name ()
  |> Result.map_error Store.mutation_error_to_string
  |> Result.map (fun () -> status_json ())

(* Presence surface. Recomputed per call — no cached state. *)
let bound_channels ~keeper_name =
  Store.bound_channels_result binding_store ~keeper_name

let bound_direct_messages ~keeper_name =
  Channel_gate_slack_dm_binding.read direct_messages_store
  |> Result.map
       (List.filter_map (fun (row : Channel_gate_slack_dm_binding.row) ->
          if String.equal row.keeper_name keeper_name then Some row.team_id
          else None))

type reach =
  | Through_rows of {
      channels : string list;
      direct_messages : string list;
      app_not_started : Slack_app.not_started option;
    }
  | Through_own_app of { team_id : string }
  | Unreachable of Slack_app.unreachable

let of_keeper ?(read_direct_messages = true) ~keeper_name () =
  if Slack_apps.discovery_pending () then
    Ok (Unreachable Slack_app.App_verifying)
  else
  match Slack_apps.keeper_app ~keeper_name with
  | Some (Slack_app.Started (Slack_app.Open { bot; connected = _ })) ->
    Ok (Through_own_app { team_id = bot.Slack_app.team_id })
  | Some (Slack_app.Started Slack_app.Verifying) ->
    Ok (Unreachable Slack_app.App_verifying)
  | Some (Slack_app.Started (Slack_app.Closed reason)) ->
    Ok (Unreachable (Slack_app.App_closed reason))
  | (Some (Slack_app.Not_started _) | None) as entry ->
    let app_not_started =
      match entry with
      | Some (Slack_app.Not_started reason) -> Some reason
      | Some (Slack_app.Started _) | None -> None
    in
    Result.bind (bound_channels ~keeper_name) (fun channels ->
      let dm_result =
        if read_direct_messages then bound_direct_messages ~keeper_name
        else Ok []
      in
      Result.map
        (fun direct_messages ->
           Through_rows { channels; direct_messages; app_not_started })
        dm_result)

let connected () =
  (* Connector-wide transport liveness: true when the shared app or any open
     Keeper app is connected. Same definition [status_json] reports (RFC
     a-keeper-has-its-own-slack-app §3.9). Per-Keeper prompt liveness uses
     {!Slack_apps.connected_for_keeper} instead. *)
  gateway_connected (shared ()).connection || Slack_apps.any_keeper_app_connected ()
