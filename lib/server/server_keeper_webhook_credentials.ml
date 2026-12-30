let route path =
  match String.split_on_char '/' path with
  | ["";"api";"v1";"keepers";keeper;"webhook-credentials"] when keeper<>"" -> Some (Uri.pct_decode keeper)
  | _ -> None

let read_route path =
  match String.split_on_char '/' path with
  | ["";"api";"v1";"keepers";keeper;"webhooks"] when keeper<>"" -> Some (Uri.pct_decode keeper)
  | _ -> None

let protocol_to_string = Lane_webhook_config.protocol_to_string

let connection_json ~base_path ~can_provision (d : Lane_addon_config.declaration) (item : Lane_webhook_config.t) =
  let owner = Patchbay_first_class.Mod_addon { run_id = d.run_id; installation_id = d.id } in
  let direction, port, destination, endpoint_path, patchbay_jack =
    match item.direction with
    | Lane_webhook_config.Inbound { output_id } ->
      let endpoint = Lane_webhook_config.endpoint_path ~installation_id:d.id ~binding_id:item.id in
      let jack = Patchbay_first_class.out_jack_to_string
          { owner; port = Patchbay_first_class.Out_addon_output output_id } in
      "inbound", output_id, `Null, `String endpoint, jack
    | Lane_webhook_config.Outbound { action_id; destination } ->
      let jack = Patchbay_first_class.in_jack_to_string
          { target = owner; port = Patchbay_first_class.In_addon_act action_id } in
      "outbound", action_id, `String destination, `Null, jack
  in
  let operator_authority =
    match d.authority with
    | Lane_addon_config.Operator_marked -> true
    | Lane_addon_config.Unmarked -> false
  in
  let credential_status =
    Lane_webhook_binding.inspect_connection ~base_path ~declaration:d item
    |> Lane_webhook_binding.credential_status_to_string
  in
  let tolerance =
    match item.timestamp_tolerance_seconds with
    | None -> `Null
    | Some seconds -> `Int seconds
  in
  `Assoc [
    "installation_id", `String d.id;
    "run_id", `String d.run_id;
    "file_name", `String (Filename.basename d.source_path);
    "source_path", `String d.source_path;
    "source_revision", `String (Agent_core_sha256.to_hex d.source_revision);
    "enabled", `Bool d.enabled;
    "operator_authority", `Bool operator_authority;
    "binding_id", `String item.id;
    "direction", `String direction;
    "port", `String port;
    "destination", destination;
    "endpoint_path", endpoint_path;
    "patchbay_jack", `String patchbay_jack;
    "protocol", `String (protocol_to_string item.protocol);
    "secret_name", `String item.secret_name;
    "timestamp_tolerance_seconds", tolerance;
    "deliver_when", Lane_webhook_condition.to_json item.deliver_when;
    "turn_context", Option.fold ~none:`Null ~some:Lane_webhook_turn_context.to_json item.turn_context;
    "credential_status", `String credential_status;
    "can_provision", `Bool can_provision;
  ]

let handle_get state ~keeper request reqd =
  let config = Mcp_server.workspace_config state in
  let base_path = config.Workspace.base_path in
  let resolved = Config_dir_resolver.resolve_for_base_path ~base_path in
  let can_provision = Server_auth_gate_wrappers.caller_mutates_keeper keeper in
  let snapshot =
    Systhread_host.run ~label:"keeper-webhook-inventory" (fun () ->
      Lane_addon_config.load
        ~packages:(Config_dir_resolver.packages_dir ~base_path)
        ~workspace:base_path
        ~directory:(Lane_addon_config.directory ~config_root:resolved.config_root.path))
  in
  let connections =
    List.concat_map
      (fun (d : Lane_addon_config.declaration) ->
        List.filter_map
          (fun (item : Lane_webhook_config.t) ->
            match item.identity with
            | Lane_webhook_config.Keeper target when String.equal target keeper ->
                Some (connection_json ~base_path ~can_provision d item)
            | Lane_webhook_config.Keeper _ | Lane_webhook_config.Installation -> None)
          d.webhooks)
      snapshot.declarations
  in
  Server_no_store.json_with_cors ~status:`OK request reqd
    (`Assoc [
      "keeper", `String keeper;
      "complete", `Bool snapshot.complete;
      "connections", `List connections;
    ])

let text fields name = match List.assoc_opt name fields with
  | Some (`String value) when value<>"" -> Ok value
  | Some _ | None -> Error (name ^ " requires a nonempty string")
type provision_request = {
  installation_id : string;
  binding_id : string;
  expected_source_revision : Agent_core_sha256.t;
  key : string;
  mode : Lane_webhook_grant.write_mode;
}

let parse body =
  let open Result.Syntax in
  let names = ["binding_id"; "expected_source_revision"; "installation_id"; "key"] in
  let invalid = Error "expected installation_id, binding_id, expected_source_revision, key and optional create_only=true" in
  try match Yojson.Safe.from_string body with
    | `Assoc fields ->
        let actual = List.sort String.compare (List.map fst fields) in
        let* mode =
          if actual = names then Ok Lane_webhook_grant.Set_key
          else if actual = List.sort String.compare ("create_only" :: names)
               && List.assoc_opt "create_only" fields = Some (`Bool true)
          then Ok Lane_webhook_grant.Create_only
          else invalid in
        let* installation_id = text fields "installation_id" in
        let* binding_id = text fields "binding_id" in
        let* revision = text fields "expected_source_revision" in
        let* expected_source_revision = Lane_addon_declaration.source_revision_of_text revision in
        let+ key = text fields "key" in
        {installation_id; binding_id; expected_source_revision; key; mode}
    | _ -> invalid
  with Yojson.Json_error _ -> Error "invalid credential request JSON"

let error_json ~detail error =
  let code = match error with
    | Lane_webhook_grant.Permission_denied -> "permission_denied"
    | Connection_denied -> "connection_denied"
    | Invalid_key _ -> "invalid_key"
    | Declaration_changed -> "declaration_changed"
    | Credential_exists -> "credential_exists"
    | Storage_unavailable -> "credential_storage_unavailable" in
  `Assoc ["error",`String detail; "code",`String code]

let handle_post state ~caller ~keeper request reqd body =
  let respond status json = Server_no_store.json_with_cors ~status request reqd json in
  match parse body with
  | Error reason -> respond `Bad_request (`Assoc ["error",`String reason])
  | Ok {installation_id; binding_id; expected_source_revision; key; mode} ->
      let config = Mcp_server.workspace_config state in
      match Lane_webhook_binding.provision ~mode ~config ~caller ~keeper ~installation_id ~binding_id ~expected_source_revision ~key with
      | Ok () ->
          Lane_addon_configuration_pass.nudge_configuration ~config;
          respond `OK (`Assoc ["state",`String "provisioned";"installation_id",`String installation_id;"binding_id",`String binding_id])
      | Error error ->
          let status = match error with
            | Lane_webhook_grant.Permission_denied | Connection_denied -> `Forbidden
            | Invalid_key _ -> `Bad_request
            | Declaration_changed | Credential_exists -> `Conflict
            | Storage_unavailable -> `Service_unavailable in
          respond status (error_json ~detail:(Lane_webhook_grant.error_to_string error) error)
