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

(* Outbound REST uses the bot token (xoxb-...). The app token (xapp-...) is read
   only by {!Slack_socket_client} for apps.connections.open. Both resolve
   through the config boundary ({!Env_config_slack}) so the token env names
   ([SLACK_BOT_TOKEN] / [SLACK_APP_TOKEN]) are defined in exactly one place and
   cannot drift between this state module and the gateway. *)
let bot_token_opt = Env_config_slack.bot_token_opt
let app_token_opt = Env_config_slack.app_token_opt

(* Why the connector cannot do its job, as a closed sum. Slack needs both
   credentials and they fail differently: without SLACK_APP_TOKEN the Socket
   Mode gateway never starts, and without SLACK_BOT_TOKEN it starts and
   receives but every reply fails ([send_message] returns [Missing_token]).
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

let credential_error_of_presence ~app_present ~bot_present =
  match Env_config_slack.unavailable_reason () with
  | Some reason -> Some (Connector_unavailable reason)
  | None ->
    if not app_present then Some Missing_app_token
    else if not bot_present then Some Missing_bot_token
    else None

let credential_error () =
  credential_error_of_presence
    ~app_present:(Option.is_some (app_token_opt ()))
    ~bot_present:(Option.is_some (bot_token_opt ()))

let gateway_state_of = function
  | Slack_gateway_state.Disconnected -> Channel_gate_connector.Gateway_disconnected
  | Awaiting_hello -> Gateway_awaiting_hello
  | Connected -> Gateway_connected
  | Reconnect_pending _ -> Gateway_reconnect_pending
  | Failed _ -> Gateway_failed

(* Bot identity. Slack has no READY dispatch; [record_ready] is called from the
   gateway's hello handler once the bot user id is known. *)
type ready_info = Channel_gate_connector.ready_info

let last_ready : ready_info option Atomic.t = Atomic.make None
let workspace_id : string option Atomic.t = Atomic.make None
let startup_error : string option Atomic.t = Atomic.make None

(* A startup error decides whether the connector is available and is its
   whole error, so a write that changes it tells readers (RFC-0480 §3.4). *)
let publish_startup_error next =
  let previous = Atomic.exchange startup_error next in
  if not (Option.equal String.equal previous next) then
    Gate_connector_announce.changed ~connector_id

let record_startup_error message = publish_startup_error (Some message)
let clear_startup_error () = publish_startup_error None

(* A Keeper's channels tab draws the bot and the workspace, so both setters
   announce (RFC-0480 §3.4). *)
let record_ready ~bot_user_id =
  Atomic.set last_ready
    (Some
       { ready_bot_user_id = bot_user_id
       ; (* NDT-OK: hello wall-clock is operator-facing telemetry only. *)
         ready_at = Gate_time_util.iso8601_of_unix (Unix.gettimeofday ()) });
  Gate_connector_announce.changed ~connector_id

let publish_workspace_id next =
  let previous = Atomic.exchange workspace_id next in
  if not (Option.equal String.equal previous next) then
    Gate_connector_announce.changed ~connector_id

let record_workspace_id value =
  let value = String.trim value in
  if not (String.equal value "") then publish_workspace_id (Some value)

let current_workspace_id () = Atomic.get workspace_id
let clear_workspace_id () = publish_workspace_id None

(* One reading of the connector, rendered by [status_json] and
   [connector_json] alike so the two views cannot disagree. Values computed
   from other fields ([connected] from [gateway_state], [pid] from
   [available]) are computed at render time, not stored beside their source. *)
type status = {
  gateway_state : Slack_gateway_state.connection_state;
  trigger_policy : Slack_gateway_state.trigger_policy;
  available : bool;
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
  updated_at : string;
  last_ready : ready_info option;
}

let read_status ~audit_limit =
  let gateway_state = Slack_socket_client.connection_state () in
  let startup_error = Atomic.get startup_error in
  let bot_present = Option.is_some (bot_token_opt ()) in
  let app_present = Option.is_some (app_token_opt ()) in
  (* Socket Mode needs the app token; without it the gateway never starts. *)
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
  let credential_error =
    credential_error_of_presence ~app_present ~bot_present
  in
  let available =
    app_present && bot_present && startup_ok && binding_store_read_ok
  in
  (* NDT-OK: status_json is a dashboard observation boundary; this timestamp
     reports gateway freshness and is not used for control flow. *)
  let updated_at = Gate_time_util.iso8601_of_unix (Unix.gettimeofday ()) in
  (* A recorded startup error is why the gateway is not running; the rest is
     downstream of it, so it stays the whole message. Otherwise report every
     independent reason at once rather than letting one mask the others. *)
  let error =
    match startup_error with
    | Some message -> message
    | None ->
      [ binding_error
      ; direct_messages_error
      ; (match gateway_state with
         | Failed msg -> Some msg
         | Disconnected | Awaiting_hello | Connected | Reconnect_pending _ ->
           None)
      ; Option.map credential_error_message credential_error
      ]
      |> List.filter_map Fun.id
      |> String.concat "; "
  in
  let recent_audit = read_recent_audit ~limit:audit_limit in
  {
    gateway_state;
    trigger_policy = Runtime_params.get Connector_trigger_params.slack;
    available;
    error;
    binding_store_path = binding_store_path ();
    audit_path = binding_audit_path ();
    binding_read;
    direct_messages_read;
    workspace_id = current_workspace_id ();
    recent_audit;
    bot_token_present = bot_present;
    app_token_present = app_present;
    updated_at;
    last_ready = Atomic.get last_ready;
  }

let snapshot_of_status (status : status) : Channel_gate_connector.snapshot =
  { available = status.available
  ; connected = gateway_connected status.gateway_state
  ; stale = false
  ; error = status.error
  ; binding_read = status.binding_read
  ; target_rows =
      Channel_gate_connector.Channel_and_direct_messages_rows status.direct_messages_read
  ; binding_store_path = status.binding_store_path
  ; audit_path = status.audit_path
  ; recent_audit = status.recent_audit
  ; updated_at = status.updated_at
  ; gateway =
      Some
        { state = gateway_state_of status.gateway_state
        ; bot_token_present = status.bot_token_present
        ; app_token_present = Some status.app_token_present
        ; trigger_policy =
            Slack_gateway_state.trigger_policy_to_string status.trigger_policy
        ; last_ready_at =
            Option.map
              (fun (ready : ready_info) -> ready.ready_at)
              status.last_ready
        ; directory = None
        }
  ; details =
      [ "capabilities", Channel_gate_connector_capability.all_json
      ; "status_source", `String "in_process_gateway"
      ; "bot_user_id", `String (match status.last_ready with Some r -> r.ready_bot_user_id | None -> "")
        (* The workspace a direct-messages row would name, so a bind form can
           offer it; [null] until [auth.test] or an event has named one. *)
      ; ( "workspace_id"
        , match status.workspace_id with Some id -> `String id | None -> `Null )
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

let connected () =
  (* The in-process gateway is the only Slack transport; its run
     loop publishes the typed connection state. Same definition [status_json]
     reports — see [gateway_connected]. *)
  gateway_connected (Slack_socket_client.connection_state ())

(* ---- Outbound REST (delegates to Slack_rest_client with the bot token) ---- *)

type send_error =
  | Missing_token
  | Rest_error of Slack_rest_client.error

let pp_send_error fmt = function
  | Missing_token ->
    Format.fprintf fmt "SLACK_BOT_TOKEN is unset or empty"
  | Rest_error e ->
    Format.fprintf fmt "slack rest error: %a" Slack_rest_client.pp_error e

let send_message ?clock ?timeout_sec ~channel_id ~content ?reply_to_message_id ()
    =
  match bot_token_opt () with
  | None -> Error Missing_token
  | Some token ->
    (match
       Slack_rest_client.send_message ?clock ?timeout_sec ~token ~channel_id
         ~text:content ?thread_ts:reply_to_message_id ()
     with
     | Ok ts -> Ok ts
     | Error e -> Error (Rest_error e))

let edit_message ?clock ?timeout_sec ~channel_id ~message_id ~content () =
  match bot_token_opt () with
  | None -> Error Missing_token
  | Some token ->
    (match
       Slack_rest_client.edit_message ?clock ?timeout_sec ~token ~channel_id
         ~ts:message_id ~text:content ()
     with
     | Ok () -> Ok ()
     | Error e -> Error (Rest_error e))

type reaction_error =
  | Reaction_missing_token
  | Reaction_failed of Slack_rest_client.add_reaction_error

let pp_reaction_error fmt = function
  | Reaction_missing_token ->
    Format.fprintf fmt
      "no Slack bot token: SLACK_BOT_TOKEN is unset or empty, or the Slack \
       connector is disabled"
  | Reaction_failed error -> Slack_rest_client.pp_add_reaction_error fmt error

let add_reaction ?clock ~channel_id ~timestamp ~name () =
  match bot_token_opt () with
  | None -> Error Reaction_missing_token
  | Some token ->
    Slack_rest_client.add_reaction ?clock ~token ~channel_id ~timestamp ~name ()
    |> Result.map_error (fun error -> Reaction_failed error)
