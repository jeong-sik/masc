let route path =
  match String.split_on_char '/' path with
  | ["";"api";"v1";"keepers";keeper;"webhook-credentials"] when keeper<>"" -> Some (Uri.pct_decode keeper)
  | _ -> None

let read_route path =
  match String.split_on_char '/' path with
  | ["";"api";"v1";"keepers";keeper;"webhooks"] when keeper<>"" -> Some (Uri.pct_decode keeper)
  | _ -> None

let respond_no_store ?(status = `OK) request reqd json =
  Server_auth.respond_no_store_json_value
    ~cors:(Server_auth.admitted_cors_headers request) ~status request reqd json

let protocol_to_string = function
  | Lane_webhook_config.Masc_v1 -> "masc_v1"
  | Lane_webhook_config.Standard_v1 -> "standard_v1"

let connection_json ~base_path ~can_provision (d : Lane_addon_config.declaration) (item : Lane_webhook_config.t) =
  let owner = Patchbay_first_class.Mod_addon { run_id = d.run_id; installation_id = d.id } in
  let direction, port, destination, endpoint_path, patchbay_jack =
    match item.direction with
    | Lane_webhook_config.Inbound { output_id } ->
      let endpoint = Printf.sprintf "/api/v1/lane-webhooks/%s/%s" (Uri.pct_encode d.id) (Uri.pct_encode item.id) in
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
    "source_revision", `String d.source_revision;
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
    "credential_status", `String credential_status;
    "can_provision", `Bool can_provision;
  ]

let handle_get state ~keeper request reqd =
  let config = Mcp_server.workspace_config state in
  let base_path = config.Workspace.base_path in
  let resolved = Config_dir_resolver.resolve_for_base_path ~base_path in
  match resolved.status with
  | Config_dir_resolver.Invalid_env_status ->
      respond_no_store ~status:`Service_unavailable request reqd
        (`Assoc ["error", `String "webhook configuration unavailable"])
  | Ready | Warn | Missing_status ->
      let can_provision =
        match Server_auth_context.current () with
        | Some { caller; state = authz } ->
            Server_auth_context.check_keeper_access ~state:authz ~caller
              ~scope:Server_auth_context.Private_mutate ~keeper
            && Keeper_access.pat_allows_keeper_mutation caller
        | None -> Server_auth.request_credential_standing () = Server_auth.Operator_credential
      in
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
      respond_no_store ~status:`OK request reqd
        (`Assoc [
          "keeper", `String keeper;
          "complete", `Bool snapshot.complete;
          "connections", `List connections;
        ])

let text fields name = match List.assoc_opt name fields with
  | Some (`String value) when value<>"" -> Ok value
  | Some _ | None -> Error (name ^ " requires a nonempty string")
let parse body =
  let open Result.Syntax in
  try match Yojson.Safe.from_string body with
    | `Assoc fields when List.sort String.compare (List.map fst fields)
        = ["binding_id";"expected_source_revision";"installation_id";"key"] ->
        let* installation_id = text fields "installation_id" in
        let* binding_id = text fields "binding_id" in
        let* expected_source_revision = text fields "expected_source_revision" in
        let+ key = text fields "key" in installation_id,binding_id,expected_source_revision,key
    | _ -> Error "expected installation_id, binding_id, expected_source_revision and key"
  with Yojson.Json_error _ -> Error "invalid credential request JSON"
let handle_post state ~caller ~keeper request reqd body =
  let respond status json = respond_no_store ~status request reqd json in
  match parse body with
  | Error reason -> respond `Bad_request (`Assoc ["error",`String reason])
  | Ok (installation_id,binding_id,expected_source_revision,key) ->
      let config = Mcp_server.workspace_config state in
      match Lane_webhook_binding.provision ~config ~caller ~keeper ~installation_id ~binding_id ~expected_source_revision ~key with
      | Ok () ->
          Lane_addon_runtime.nudge_configuration ~config;
          respond `OK (`Assoc ["state",`String "provisioned";"installation_id",`String installation_id;"binding_id",`String binding_id])
      | Error error ->
          let status = match error with
            | Lane_webhook_grant.Permission_denied | Connection_denied -> `Forbidden
            | Invalid_key _ -> `Bad_request
            | Declaration_changed -> `Conflict | Storage_unavailable -> `Service_unavailable in
          respond status (`Assoc ["error",`String (Lane_webhook_grant.error_to_string error)])
