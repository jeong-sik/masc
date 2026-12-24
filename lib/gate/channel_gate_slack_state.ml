(* Channel_gate_slack_state — Slack in-process connector state.

   Implements {!Channel_gate_connector.STATUS} so it can be registered at
   server startup via [Channel_gate_connector.register (module Channel_gate_slack_state)].

   The in-process Slack gateway ({!Slack_socket_client}) runs one socket per
   Keeper app and is the only Slack transport. The connector's status is the
   sum of those apps: it is connected while one of them is, and its
   workspaces are theirs. *)

let connector_id = Gate_connector_announce.slack
let display_name = "Slack"
let channel = "slack"

let gateway_state_of = function
  | Slack_gateway_state.Disconnected -> Channel_gate_connector.Gateway_disconnected
  | Awaiting_hello -> Gateway_awaiting_hello
  | Connected -> Gateway_connected
  | Reconnect_pending _ -> Gateway_reconnect_pending
  | Failed _ -> Gateway_failed

let record_startup_error message = Slack_apps.set_startup_error (Some message)
let clear_startup_error () = Slack_apps.set_startup_error None

let non_blank reason = if String.equal (String.trim reason) "" then None else Some reason

let keeper_app_row (k : Slack_apps.keeper_app_snapshot) :
    Channel_gate_connector.slack_app_row =
  match k.entry with
  | Slack_app.Started Slack_app.Verifying ->
    let error =
      match k.gateway_state with
      | Slack_gateway_state.Reconnect_pending { reason; _ } -> non_blank reason
      | Slack_gateway_state.Failed reason ->
        Some (Slack_app.close_reason_to_string reason)
      | Slack_gateway_state.Disconnected
      | Slack_gateway_state.Awaiting_hello
      | Slack_gateway_state.Connected ->
        None
    in
    { Channel_gate_connector.keeper_name = k.keeper_name
    ; phase = Channel_gate_connector.Slack_app_verifying
    ; connected = false
    ; gateway_state = gateway_state_of k.gateway_state
    ; bot_user_id = None
    ; bot_name = None
    ; workspace_id = k.workspace_id
    ; workspace_name = None
    ; error
    ; granted_scopes = k.granted_scopes
    }
  | Slack_app.Started (Slack_app.Open { bot; connected }) ->
    { Channel_gate_connector.keeper_name = k.keeper_name
    ; phase = Channel_gate_connector.Slack_app_open
    ; connected
    ; gateway_state = gateway_state_of k.gateway_state
    ; bot_user_id = Some bot.Slack_app.bot_user_id
    ; bot_name = bot.Slack_app.bot_name
    ; workspace_id = Some bot.Slack_app.team_id
    ; workspace_name = bot.Slack_app.team_name
    ; error = None
    ; granted_scopes = k.granted_scopes
    }
  | Slack_app.Started (Slack_app.Closed reason) ->
    { Channel_gate_connector.keeper_name = k.keeper_name
    ; phase = Channel_gate_connector.Slack_app_closed
    ; connected = false
    ; gateway_state = Channel_gate_connector.Gateway_failed
    ; bot_user_id = None
    ; bot_name = None
    ; workspace_id = k.workspace_id
    ; workspace_name = None
    ; error = Some (Slack_app.close_reason_to_string reason)
    ; granted_scopes = k.granted_scopes
    }
  | Slack_app.Not_started refusal ->
    { Channel_gate_connector.keeper_name = k.keeper_name
    ; phase = Channel_gate_connector.Slack_app_refused
    ; connected = false
    ; gateway_state = Channel_gate_connector.Gateway_disconnected
    ; bot_user_id = None
    ; bot_name = None
    ; workspace_id = None
    ; workspace_name = None
    ; error = Some (Slack_app.refusal_to_string refusal)
    ; granted_scopes = k.granted_scopes
    }

(* An open Keeper app's workspace, from its verified bot identity. *)
let open_workspace (k : Slack_apps.keeper_app_snapshot) =
  match k.entry with
  | Slack_app.Started (Slack_app.Open { bot; _ }) -> Some bot.Slack_app.team_id
  | Slack_app.Started (Slack_app.Verifying | Slack_app.Closed _) | Slack_app.Not_started _ ->
    None

let open_connected (k : Slack_apps.keeper_app_snapshot) =
  match k.entry with
  | Slack_app.Started (Slack_app.Open { connected; _ }) -> connected
  | Slack_app.Started (Slack_app.Verifying | Slack_app.Closed _) | Slack_app.Not_started _ ->
    false

(* One atomic snapshot of the app table, so the startup error and every
   Keeper app come from the same moment (RFC a-keeper-has-its-own-slack-app
   §3.9). A recorded startup error is why no gateway runs, so it stands alone
   in [error]; otherwise an invalid [slack] section comes first, then each
   Keeper app's problem. A switched-off [slack] section is reported via
   [enabled = false] and [config_state = Config_disabled], not in [error]. *)
let snapshot () : Channel_gate_connector.snapshot =
  let apps = Slack_apps.snapshot () in
  let connector_state = Env_config_slack.connector_state () in
  let enabled =
    match connector_state with
    | Env_config_slack.Enabled -> true
    | Env_config_slack.Disabled | Env_config_slack.Invalid_configuration _ -> false
  in
  let config_state =
    match apps.startup_error, connector_state with
    | Some detail, (Env_config_slack.Enabled | Disabled | Invalid_configuration _) ->
      Channel_gate_connector.Config_invalid detail
    | None, Env_config_slack.Invalid_configuration detail ->
      Channel_gate_connector.Config_invalid detail
    | None, Env_config_slack.Disabled -> Channel_gate_connector.Config_disabled
    | None, Env_config_slack.Enabled -> Channel_gate_connector.Config_enabled
  in
  let workspace_ids = List.filter_map open_workspace apps.keepers |> List.sort_uniq String.compare in
  let connected = List.exists open_connected apps.keepers in
  let available =
    enabled && Option.is_none apps.startup_error
    && not (List.is_empty workspace_ids)
  in
  let config_error =
    match connector_state with
    | Env_config_slack.Enabled | Env_config_slack.Disabled -> None
    | Env_config_slack.Invalid_configuration detail -> Some detail
  in
  let error =
    match apps.startup_error with
    | Some message -> message
    | None -> String.concat "; " (Option.to_list config_error @ apps.problems)
  in
  { available
  ; connected
  ; stale = false
  ; error
  ; (* NDT-OK: status_json is a dashboard observation boundary; this timestamp
       reports gateway freshness and is not used for control flow. *)
    updated_at = Gate_time_util.iso8601_of_unix (Unix.gettimeofday ())
  ; bot_token_present = None
  ; credential_source = None
  ; imessage = None
  ; imessage_config = None
  ; runtime =
      Channel_gate_connector.Gateway
        { state =
            (if connected then Channel_gate_connector.Gateway_connected
             else Channel_gate_connector.Gateway_disconnected)
        ; enabled
        ; config_state
        ; trigger_policy =
            Slack_gateway_state.trigger_policy_to_string
              (Runtime_params.get Connector_trigger_params.slack)
        ; sockets =
            Channel_gate_connector.Keeper_app_sockets
              { apps = List.map keeper_app_row apps.keepers
              ; stray_files = apps.stray_files
              ; folder_error = apps.folder_unread
              }
        }
  ; details =
      [ "status_source", `String "in_process_gateway"
      ; "workspace_ids", `List (List.map (fun id -> `String id) workspace_ids)
      ; "pid", `Int (if available then Unix.getpid () else 0)
      ]
  }

let status_json () = Channel_gate_connector.snapshot_status_json ~channel (snapshot ())

type reach =
  | Through_own_app of { team_id : string }
  | Unreachable of Slack_app.unreachable

let of_keeper ~keeper_name =
  if Slack_apps.discovery_pending () then Unreachable Slack_app.App_verifying
  else
    match Slack_apps.keeper_app ~keeper_name with
    | Some (Slack_app.Started (Slack_app.Open { bot; connected = _ })) ->
      Through_own_app { team_id = bot.Slack_app.team_id }
    | Some (Slack_app.Started Slack_app.Verifying) -> Unreachable Slack_app.App_verifying
    | Some (Slack_app.Started (Slack_app.Closed reason)) ->
      Unreachable (Slack_app.App_closed reason)
    | Some (Slack_app.Not_started refusal) -> Unreachable (Slack_app.App_not_started refusal)
    | None -> Unreachable Slack_app.No_app_file

(* Connector-wide transport liveness: true when any open Keeper app is
   connected, the definition [status_json] reports (RFC
   a-keeper-has-its-own-slack-app §3.9). Per-Keeper prompt liveness uses
   {!Slack_apps.connected_for_keeper} instead. *)
let connected () = Slack_apps.any_keeper_app_connected ()
