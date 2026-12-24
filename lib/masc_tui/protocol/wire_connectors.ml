open Json_decode_fields
open Wire_common
open Result.Syntax

let connector_unbind_path ~connector =
  "/api/v1/gate/connector/unbind?name=" ^ percent_encode (String.trim connector)

let connectors_path = Connectors_graphql_query.get_path

(* [handle_gate_connector_bind] reads the connector from the [name] query
   parameter and refuses a request without it. *)
let connector_bind_path ~connector =
  "/api/v1/gate/connector/bind?name=" ^ percent_encode (String.trim connector)

type connector_connection =
  | Connector_connected
  | Connector_connected_unavailable
  | Connector_disconnected
  | Connector_offline
  | Connector_stale

type binding_target =
  | Channel_target of string
  | Server_target of string

let binding_target_id = function
  | Channel_target id | Server_target id -> id

let equal_binding_target a b =
  match (a, b) with
  | Channel_target x, Channel_target y
  | Server_target x, Server_target y ->
      String.equal x y
  | Channel_target _, Server_target _
  | Server_target _, Channel_target _ ->
      false

type unmentioned_stance =
  | Unmentioned_wake
  | Unmentioned_passive
  | Unmentioned_ignore

type binding_stance = {
  trigger : string option;
  unmentioned : unmentioned_stance;
}

type connector_binding = {
  target : binding_target;
  keeper_name : string;
  stance : binding_stance option;
}

type connector_bindings =
  | Bindings_read of connector_binding list
  | Bindings_unreadable of string

type gateway_state =
  | Gateway_disconnected
  | Gateway_awaiting_hello
  | Gateway_identifying
  | Gateway_resuming
  | Gateway_connected
  | Gateway_reconnect_pending
  | Gateway_failed

type directory_state =
  | Directory_not_started
  | Directory_refreshing
  | Directory_complete
  | Directory_partial

type server_directory = {
  bot_user_name : string option;
  guild_count : int;
  directory_state : directory_state;
  authentication_failed : string list;
  permission_denied : string list;
  directory_errors : string list;
}

type connector_config_state =
  | Config_enabled
  | Config_disabled
  | Config_invalid of string

type connector_gateway = {
  gateway_state : gateway_state;
  bot_token_present : bool option;
  config_state : connector_config_state;
  trigger_policy : string;
  last_ready_at : string option;
  server_directory : server_directory option;
}

type connector_row = {
  connector_id : string;
  display_name : string;
  connection : connector_connection;
  enabled : bool;
  config_state : connector_config_state;
  error : string option;
  configured_bindings : connector_bindings option;
  gateway : connector_gateway option;
}

let non_blank_opt = function
  | None -> None
  | Some text -> if String.equal (String.trim text) "" then None else Some text

let connection_of_wire : Connectors_graphql_t.connection -> connector_connection =
  function
  | Connectors_graphql_t.Connection_connected -> Connector_connected
  | Connectors_graphql_t.Connection_connected_unavailable -> Connector_connected_unavailable
  | Connectors_graphql_t.Connection_disconnected -> Connector_disconnected
  | Connectors_graphql_t.Connection_offline -> Connector_offline
  | Connectors_graphql_t.Connection_stale -> Connector_stale

let gateway_state_of_wire : Connectors_graphql_t.gateway_state -> gateway_state =
  function
  | Connectors_graphql_t.Gateway_disconnected -> Gateway_disconnected
  | Connectors_graphql_t.Gateway_awaiting_hello -> Gateway_awaiting_hello
  | Connectors_graphql_t.Gateway_identifying -> Gateway_identifying
  | Connectors_graphql_t.Gateway_resuming -> Gateway_resuming
  | Connectors_graphql_t.Gateway_connected -> Gateway_connected
  | Connectors_graphql_t.Gateway_reconnect_pending -> Gateway_reconnect_pending
  | Connectors_graphql_t.Gateway_failed -> Gateway_failed

let directory_state_of_wire : Connectors_graphql_t.directory_phase -> directory_state =
  function
  | Connectors_graphql_t.Directory_not_started -> Directory_not_started
  | Connectors_graphql_t.Directory_refreshing -> Directory_refreshing
  | Connectors_graphql_t.Directory_complete -> Directory_complete
  | Connectors_graphql_t.Directory_partial -> Directory_partial

let unmentioned_of_wire : Connectors_graphql_t.unmentioned -> unmentioned_stance =
  function
  | Connectors_graphql_t.Unmentioned_ignore -> Unmentioned_ignore
  | Connectors_graphql_t.Unmentioned_passive -> Unmentioned_passive
  | Connectors_graphql_t.Unmentioned_wake -> Unmentioned_wake

let decode_connector_directory (d : Connectors_graphql_t.directory) =
  {
    bot_user_name = non_blank_opt d.bot_user_name;
    guild_count = d.guild_count;
    directory_state = directory_state_of_wire d.phase;
    authentication_failed = d.authentication_failed;
    permission_denied = d.permission_denied;
    directory_errors = d.errors;
  }

let decode_connector_config_state (c : Connectors_graphql_t.config_state) =
  match c.state with
  | Connectors_graphql_t.Config_enabled -> Ok Config_enabled
  | Connectors_graphql_t.Config_disabled -> Ok Config_disabled
  | Connectors_graphql_t.Config_invalid ->
      let* reason =
        match c.reason with
        | Some reason ->
            required_text ~what:"gateConnectors configState reason" reason
        | None -> Error "gateConnectors configState INVALID requires a reason"
      in
      Ok (Config_invalid reason)

let decode_connector_gateway (g : Connectors_graphql_t.gateway) =
  let* trigger_policy = required_text ~what:"gateConnectors triggerPolicy" g.trigger_policy in
  let* config_state = decode_connector_config_state g.config_state in
  Ok
    {
      gateway_state = gateway_state_of_wire g.state;
      bot_token_present = g.bot_token_present;
      config_state;
      trigger_policy;
      last_ready_at = non_blank_opt g.last_ready_at;
      server_directory = Option.map decode_connector_directory g.directory;
    }

let decode_connector_target (t : Connectors_graphql_t.target) =
  let* id = required_text ~what:"gateConnectors target id" t.id in
  let* keeper_name = required_text ~what:"gateConnectors target keeperName" t.keeper_name in
  let target =
    match t.kind with
    | Connectors_graphql_t.Target_channel -> Channel_target id
    | Connectors_graphql_t.Target_server -> Server_target id
  in
  let stance =
    Option.map
      (fun (s : Connectors_graphql_t.stance) ->
        {
          trigger = non_blank_opt s.trigger;
          unmentioned = unmentioned_of_wire s.unmentioned;
        })
      t.stance
  in
  Ok { target; keeper_name; stance }

let decode_connector_bindings : Connectors_graphql_t.bindings -> _ = function
  | Connectors_graphql_t.GateConnectorBindingsRead { targets } ->
      let* bindings = map_result decode_connector_target targets in
      Ok (Bindings_read bindings)
  | Connectors_graphql_t.GateConnectorBindingsUnreadable { reason } ->
      let* reason = required_text ~what:"gateConnectors unreadable reason" reason in
      Ok (Bindings_unreadable reason)

let decode_connector_row (c : Connectors_graphql_t.connector) =
  let* connector_id = required_text ~what:"gateConnectors connectorId" c.connector_id in
  let* display_name = required_text ~what:"gateConnectors displayName" c.display_name in
  let* config_state = decode_connector_config_state c.config_state in
  let* configured_bindings =
    match c.bindings with
    | None -> Ok None
    | Some bindings ->
        let* decoded = decode_connector_bindings bindings in
        Ok (Some decoded)
  in
  let* gateway =
    match c.gateway with
    | None -> Ok None
    | Some g ->
        let* decoded = decode_connector_gateway g in
        Ok (Some decoded)
  in
  Ok
    {
      connector_id;
      display_name;
      connection = connection_of_wire c.connection;
      enabled = c.enabled;
      config_state;
      error = non_blank_opt c.error;
      configured_bindings;
      gateway;
    }

let decode_connectors json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Connectors_graphql_t.query_root) =
    try
      Ok
        (Connectors_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("connectors GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("connectors GraphQL JSON error: " ^ msg)
  in
  map_result decode_connector_row root.gate_connectors

let unmentioned_to_wire = function
  | Unmentioned_wake -> "wake"
  | Unmentioned_passive -> "passive"
  | Unmentioned_ignore -> "ignore"

type bind_stance = {
  requested_trigger : string option;
  requested_unmentioned : unmentioned_stance option;
}

let no_bind_stance = { requested_trigger = None; requested_unmentioned = None }

(* [handle_gate_connector_bind] takes [channel_id], or on Discord
   [target_kind] with [target_id]; Discord also reads [trigger] and
   [unmentioned]. A plain channel with no stance keeps the [channel_id] body
   every connector reads; any other body names its target kind. *)
let encode_connector_bind ~target ~keeper_name ~stance =
  let { requested_trigger; requested_unmentioned } = stance in
  let target_fields =
    match (target, requested_trigger, requested_unmentioned) with
    | Channel_target channel_id, None, None ->
        [ ("channel_id", `String channel_id) ]
    | Channel_target id, (Some _ | None), (Some _ | None) ->
        [ ("target_kind", `String "channel"); ("target_id", `String id) ]
    | Server_target id, (Some _ | None), (Some _ | None) ->
        [ ("target_kind", `String "server"); ("target_id", `String id) ]
  in
  let stance_fields =
    Option.fold ~none:[]
      ~some:(fun trigger -> [ ("trigger", `String trigger) ])
      requested_trigger
    @ Option.fold ~none:[]
        ~some:(fun unmentioned ->
          [ ("unmentioned", `String (unmentioned_to_wire unmentioned)) ])
        requested_unmentioned
  in
  `Assoc
    (target_fields @ [ ("keeper_name", `String keeper_name) ] @ stance_fields)

(* [handle_gate_connector_unbind] takes [channel_id], or [target_kind] with
   [target_id] on Discord. [keeper_name] makes the server refuse a row that
   has since gone to another Keeper. *)
let encode_connector_unbind ~target ~keeper_name =
  let target_fields =
    match target with
    | Channel_target channel_id -> [ ("channel_id", `String channel_id) ]
    | Server_target server_id ->
        [ ("target_kind", `String "server"); ("target_id", `String server_id) ]
  in
  `Assoc (target_fields @ [ ("keeper_name", `String keeper_name) ])

type connector_name_scope = Channel_names | Server_names | Person_names

let connector_names_path ~connector ~scope =
  Connector_names_graphql_query.get_path ~connector
    ~scope:
      (match scope with
       | Channel_names -> Connector_names_graphql_t.Name_scope_channel
       | Server_names -> Connector_names_graphql_t.Name_scope_server
       | Person_names -> Connector_names_graphql_t.Name_scope_person)

type connector_name_mapping = {
  id : string;
  name : string;
}

type connector_names_page = {
  connector_id : string;
  kind : connector_name_scope;
  total : int;
  has_more : bool;
  mappings : connector_name_mapping list;
}

let decode_connector_name_mapping (m : Connector_names_graphql_t.mapping) =
  let* id = required_text ~what:"gateConnectorNames mapping id" m.id in
  let* name = required_text ~what:"gateConnectorNames mapping name" m.name in
  Ok { id; name }

(* The answer names no scope: the query asked for one, so the page is that
   scope's. *)
let decode_connector_names_page ~scope json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Connector_names_graphql_t.query_root) =
    try
      Ok
        (Connector_names_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("connector names GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("connector names GraphQL JSON error: " ^ msg)
  in
  let names = root.gate_connector_names in
  let* connector_id =
    required_text ~what:"gateConnectorNames connectorId" names.connector_id
  in
  let* total = nonnegative ~what:"gateConnectorNames total" names.total in
  let* mappings = map_result decode_connector_name_mapping names.mappings in
  Ok { connector_id; kind = scope; total; has_more = names.has_more; mappings }
