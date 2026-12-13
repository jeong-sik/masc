module H = Http_server_eio
module Ingress = Lane_webhook_ingress
let prefix = "/api/v1/lane-webhooks/"
let evidence_path = "/api/v1/lane-webhook-receipts/"

let reply request reqd status value =
  H.Response.json_value ~request ~status ~extra_headers:["cache-control","no-store"] value reqd

let failure request reqd status detail = reply request reqd status (Server_refusal.json detail)
let tail ~prefix request =
  let uri = Uri.of_string request.Httpun.Request.target in
  let path = Uri.path uri in
  if Uri.query uri<>[] || not (String.starts_with ~prefix path) then [] else
    String.sub path (String.length prefix) (String.length path-String.length prefix)
    |> String.split_on_char '/'

let receive request reqd =
  match tail ~prefix request, Server_auth.current_server_state () with
  | _,None -> failure request reqd `Service_unavailable "workspace unavailable"
  | [installation_id;binding_id],Some state when installation_id<>"" && binding_id<>"" ->
      let config = Mcp_server.workspace_config state in
      H.Request.read_body_async_with_limit reqd ~max_bytes:H.Request.max_body_bytes
        ~on_error:(function
          | H.Request.Too_large _ -> failure request reqd `Payload_too_large "request too large"
          | Internal _ -> failure request reqd `Bad_request "request body unavailable")
        ~on_body:(fun body ->
          match Ingress.accept_http ~config ~installation_id ~binding_id ~headers:(Httpun.Headers.to_list request.headers) ~body with
          | Ok (Ingress.Event_retained {event_id;acceptance}) ->
              let status = match acceptance with Lane_webhook_ingress_store.Retained -> "retained" | Already_retained -> "already_retained" in
              reply request reqd `Accepted (`Assoc ["event_id",`String event_id;"state",`String status])
          | Ok (Ingress.Challenge_response challenge_json) ->
              reply request reqd `OK challenge_json
          | Error Ingress.Binding_not_found -> failure request reqd `Not_found "webhook binding unavailable"
          | Error Authentication_failed -> failure request reqd `Unauthorized "invalid webhook signature"
          | Error (Invalid_payload _) -> failure request reqd `Bad_request "invalid signed webhook payload"
          | Error Delivery_conflict -> failure request reqd `Conflict "delivery ID already identifies another receipt"
          | Error Service_unavailable -> failure request reqd `Service_unavailable "webhook unavailable")
  | _,Some _ -> failure request reqd `Not_found "unknown webhook route"

let read state _caller request reqd =
  let config = Mcp_server.workspace_config state in
  let operator = Server_auth.request_credential_standing () = Server_auth.Operator_credential in
  let can_read_keeper keeper = match Server_auth_context.current () with
    | Some {caller;state} -> Server_auth_context.check_keeper_access ~state ~caller ~scope:Private_read ~keeper
    | None -> false in
  let read_event event_id raw =
    let event_id = Uri.pct_decode event_id in
    match Lane_webhook_ingress_store.authorized_body ~config ~operator ~can_read_keeper ~event_id with
    | Ok (Some (_,body)) when raw -> H.Response.bytes ~content_type:"application/json"
        ~headers:["cache-control","no-store";"x-content-type-options","nosniff"] body reqd
    | Ok (Some (row,body)) ->
        (match Lane_webhook_ingress_store.evidence_json ~decode:Lane_webhook_wire.payload row body with
         | Ok value -> reply request reqd `OK value
         | Error _ -> failure request reqd `Service_unavailable "webhook evidence unavailable")
    | Ok None -> failure request reqd `Not_found "webhook receipt unavailable"
    | Error _ -> failure request reqd `Service_unavailable "webhook evidence unavailable" in
  match tail ~prefix:evidence_path request with
  | [event_id;"body"] when event_id<>"" -> read_event event_id true
  | [event_id] when event_id<>"" -> read_event event_id false
  | _ -> failure request reqd `Not_found "unknown receipt route"

let activity state _actor request reqd =
  let module A = External_activity in
  let module Access = Server_auth_context in
  let bad_cursor () = failure request reqd `Bad_request "invalid activity cursor" in
  match Access.current () with
  | Some { caller; state = authz } when Access.is_admin_session caller ->
      let read before =
        (* Match the timeline's roster: operator and owned personal Keepers.
           A grant for someone else's shared Keeper does not expand this feed. *)
        let readers = Access.visible_keeper_names ~state:authz caller
          |> List.filter (fun keeper -> Access.can_read_keeper_private ~state:authz caller ~keeper)
          |> List.filter_map (fun name ->
            Lane_webhook_grant.subject_in ~state:authz name
            |> Option.map (fun principal -> A.Keeper { name; principal })) in
        let base_path = (Mcp_server.workspace_config state).base_path in
        match A.page ~base_path ~readers:(A.Installation :: readers) ~before with
        | Ok json -> reply request reqd `OK json
        | Error Invalid_cursor -> bad_cursor ()
        | Error Unavailable -> failure request reqd `Service_unavailable "external activity unavailable" in
      (match Uri.query (Uri.of_string request.Httpun.Request.target) with
       | [] -> read None
       | ["before", [id]] when id <> "" -> read (Some id)
       | _ -> bad_cursor ())
  | Some _ | None -> failure request reqd `Forbidden "administrator session required"

let respond_no_store ?(status = `OK) request reqd json =
  Server_auth.respond_no_store_json_value
    ~cors:(Server_auth.admitted_cors_headers request) ~status request reqd json

let binding_schema_flags = function
  | Some (`Assoc root) ->
      let props =
        match List.assoc_opt "properties" root with
        | Some (`Assoc p) -> p
        | Some _ | None -> []
      in
      let forbids_sources =
        match List.assoc_opt "sources" props with
        | Some (`Assoc src) ->
            (match List.assoc_opt "maxItems" src with
             | Some (`Int 0) -> true
             | Some _ | None -> false)
        | Some _ | None -> false
      in
      let forbids_records =
        match List.assoc_opt "additionalProperties" root with
        | Some (`Bool false) -> not (List.mem_assoc "records" props)
        | Some _ | None -> false
      in
      forbids_sources, forbids_records
  | Some _ | None -> false, false

let protocol_to_string = Lane_webhook_config.protocol_to_string

let declaration_webhooks_json ~base_path ~can_provision_installation ~can_provision_keeper
    (d : Lane_addon_config.declaration) =
  let owner = Patchbay_first_class.Mod_addon { run_id = d.run_id; installation_id = d.id } in
  let operator_authority =
    match d.authority with
    | Lane_addon_config.Operator_marked -> true
    | Lane_addon_config.Unmarked -> false
  in
  let forbids_binding_sources, forbids_binding_records =
    binding_schema_flags d.package.binding_schema
  in
  let available_outputs = List.map fst d.package.outputs in
  let available_actions = Option.to_list d.package.action_tool @ d.package.exported_tools in
  let allow_dynamic_ports = Lane_webhook_config.is_dynamic_port_package d.package.id in
  let bindings =
    List.map
      (fun (item : Lane_webhook_config.t) ->
        let direction, port, destination, endpoint_path, patchbay_jack =
          match item.direction with
          | Lane_webhook_config.Inbound { output_id } ->
              let endpoint =
                Printf.sprintf "/api/v1/lane-webhooks/%s/%s" (Uri.pct_encode d.id) (Uri.pct_encode item.id)
              in
              let jack =
                Patchbay_first_class.out_jack_to_string
                  { owner; port = Patchbay_first_class.Out_addon_output output_id }
              in
              "inbound", output_id, `Null, `String endpoint, jack
          | Lane_webhook_config.Outbound { action_id; destination } ->
              let jack =
                Patchbay_first_class.in_jack_to_string
                  { target = owner; port = Patchbay_first_class.In_addon_act action_id }
              in
              "outbound", action_id, `String destination, `Null, jack
        in
        let credential_status =
          Lane_webhook_binding.inspect_connection ~base_path ~declaration:d item
          |> Lane_webhook_binding.credential_status_to_string
        in
        let can_provision =
          match item.identity with
          | Lane_webhook_config.Installation -> can_provision_installation
          | Lane_webhook_config.Keeper name -> can_provision_keeper name
        in
        let tolerance =
          match item.timestamp_tolerance_seconds with
          | None -> `Null
          | Some seconds -> `Int seconds
        in
        `Assoc [
          "id", `String item.id;
          "identity", Lane_webhook_config.identity_to_json item.identity;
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
        ])
      d.webhooks
  in
  `Assoc [
    "installation_id", `String d.id;
    "run_id", `String d.run_id;
    "package_id", `String d.package.id;
    "manifest_path", `String d.manifest_path;
    "file_name", `String (Filename.basename d.source_path);
    "source_path", `String d.source_path;
    "source_revision", `String d.source_revision;
    "enabled", `Bool d.enabled;
    "operator_authority", `Bool operator_authority;
    "forbids_binding_sources", `Bool forbids_binding_sources;
    "forbids_binding_records", `Bool forbids_binding_records;
    "allow_dynamic_ports", `Bool allow_dynamic_ports;
    "available_outputs", `List (List.map (fun s -> `String s) available_outputs);
    "available_actions", `List (List.map (fun s -> `String s) available_actions);
    "bindings", `List bindings;
  ]

let can_mutate_keeper keeper =
  match Server_auth_context.current () with
  | Some { caller; state = authz } ->
      Server_auth_context.check_keeper_access ~state:authz ~caller
        ~scope:Server_auth_context.Private_mutate ~keeper
      && Keeper_access.pat_allows_keeper_mutation caller
  | None -> Server_auth.request_credential_standing () = Server_auth.Operator_credential

let list_webhooks state _actor request reqd =
  let query =
    Uri.query (Uri.of_string request.Httpun.Request.target)
    |> List.filter (fun (name, _) ->
         not (String.equal name "expected_base_path")
         && not (String.equal name "expected_masc_root"))
  in
  let filter_result =
    match query with
    | [] -> Ok None
    | ["installation_id", [id]] when String.trim id <> "" -> Ok (Some id)
    | _ :: _ -> Error "invalid installation_id query parameter"
  in
  match filter_result with
  | Error detail -> respond_no_store ~status:`Bad_request request reqd (Server_refusal.json detail)
  | Ok installation_filter ->
      let config = Mcp_server.workspace_config state in
      let base_path = config.Workspace.base_path in
      let resolved = Config_dir_resolver.resolve_for_base_path ~base_path in
      match resolved.status with
      | Config_dir_resolver.Invalid_env_status ->
          respond_no_store ~status:`Service_unavailable request reqd
            (Server_refusal.json "webhook configuration unavailable")
      | Ready | Warn | Missing_status ->
          let can_provision_installation =
            match Server_auth_context.current () with
            | Some { caller; _ } -> Server_auth_context.is_admin_session caller
            | None -> Server_auth.request_credential_standing () = Server_auth.Operator_credential
          in
          let can_provision_keeper = can_mutate_keeper in
          let snapshot =
            Systhread_host.run ~label:"lane-addon-webhook-inventory" (fun () ->
              Lane_addon_config.load
                ~packages:(Config_dir_resolver.packages_dir ~base_path)
                ~workspace:base_path
                ~directory:(Lane_addon_config.directory ~config_root:resolved.config_root.path))
          in
          let matching =
            match installation_filter with
            | None -> snapshot.declarations
            | Some id ->
                List.filter
                  (fun (d : Lane_addon_config.declaration) -> String.equal d.id id)
                  snapshot.declarations
          in
          let declarations =
            List.map
              (declaration_webhooks_json ~base_path ~can_provision_installation ~can_provision_keeper)
              matching
          in
          respond_no_store ~status:`OK request reqd
            (`Assoc [
              "complete", `Bool snapshot.complete;
              "declarations", `List declarations;
            ])

let parse_credential_body body =
  let open Result.Syntax in
  let text fields name =
    match List.assoc_opt name fields with
    | Some (`String value) when value <> "" -> Ok value
    | Some _ | None -> Error (name ^ " requires a nonempty string")
  in
  try
    match Yojson.Safe.from_string body with
    | `Assoc fields
      when List.sort String.compare (List.map fst fields)
           = ["binding_id"; "expected_source_revision"; "installation_id"; "key"] ->
        let* installation_id = text fields "installation_id" in
        let* binding_id = text fields "binding_id" in
        let* expected_source_revision = text fields "expected_source_revision" in
        let+ key = text fields "key" in
        installation_id, binding_id, expected_source_revision, key
    | _ -> Error "expected installation_id, binding_id, expected_source_revision and key"
  with Yojson.Json_error _ -> Error "invalid credential request JSON"

let max_credential_body_bytes = 65_536

let provision_installation_credential state _actor request reqd =
  H.Request.read_body_async_with_limit reqd ~max_bytes:max_credential_body_bytes
    ~on_error:(function
      | H.Request.Too_large _ ->
          respond_no_store ~status:`Payload_too_large request reqd
            (`Assoc ["error", `String "request too large"])
      | Internal _ ->
          respond_no_store ~status:`Bad_request request reqd
            (`Assoc ["error", `String "request body unavailable"]))
    ~on_body:(fun body ->
      match parse_credential_body body with
      | Error reason ->
          respond_no_store ~status:`Bad_request request reqd (`Assoc ["error", `String reason])
      | Ok (installation_id, binding_id, expected_source_revision, key) ->
          let config = Mcp_server.workspace_config state in
          match
            Lane_webhook_binding.provision_installation
              ~config ~installation_id ~binding_id ~expected_source_revision ~key
          with
          | Ok () ->
              Lane_addon_runtime.nudge_configuration ~config;
              respond_no_store ~status:`OK request reqd
                (`Assoc [
                  "state", `String "provisioned";
                  "installation_id", `String installation_id;
                  "binding_id", `String binding_id;
                ])
          | Error error ->
              let status, detail =
                match error with
                | Lane_webhook_grant.Permission_denied ->
                    `Forbidden, "administrator session required for installation webhook credentials"
                | Connection_denied ->
                    `Forbidden,
                    "webhook connection is unavailable or requires operator_authority = true on an enabled installation webhook"
                | Invalid_key reason -> `Bad_request, reason
                | Declaration_changed -> `Conflict, Lane_webhook_grant.error_to_string error
                | Storage_unavailable -> `Service_unavailable, Lane_webhook_grant.error_to_string error
              in
              respond_no_store ~status request reqd (`Assoc ["error", `String detail]))

let parse_poke_body body =
  let open Result.Syntax in
  let text fields name =
    match List.assoc_opt name fields with
    | Some (`String value) when String.trim value <> "" -> Ok value
    | Some _ | None -> Error (name ^ " requires a nonempty string")
  in
  let default_payload =
    `Assoc ["trigger_kind", `String "call_poke"; "source", `String "patchbay_poke"]
  in
  try
    match Yojson.Safe.from_string body with
    | `Assoc fields ->
        let names = List.map fst fields in
        let unique = List.length names = List.length (List.sort_uniq String.compare names) in
        let allowed = ["installation_id"; "binding_id"; "payload"] in
        if not unique || List.exists (fun k -> not (List.mem k allowed)) names then
          Error "expected installation_id, binding_id and optional payload"
        else
          let* installation_id = text fields "installation_id" in
          let* binding_id = text fields "binding_id" in
          let payload =
            match List.assoc_opt "payload" fields with
            | None | Some `Null -> default_payload
            | Some value -> value
          in
          Ok (installation_id, binding_id, payload)
    | _ -> Error "poke request requires a JSON object"
  with Yojson.Json_error _ -> Error "invalid poke request JSON"

let poke_inbound_webhook state _actor request reqd =
  H.Request.read_body_async_with_limit reqd ~max_bytes:max_credential_body_bytes
    ~on_error:(function
      | H.Request.Too_large _ ->
          respond_no_store ~status:`Payload_too_large request reqd
            (`Assoc ["error", `String "request too large"])
      | Internal _ ->
          respond_no_store ~status:`Bad_request request reqd
            (`Assoc ["error", `String "request body unavailable"]))
    ~on_body:(fun body ->
      match parse_poke_body body with
      | Error reason ->
          respond_no_store ~status:`Bad_request request reqd (`Assoc ["error", `String reason])
      | Ok (installation_id, binding_id, payload) ->
          let config = Mcp_server.workspace_config state in
          match
            Ingress.poke ~config ~installation_id ~binding_id
              ~can_trigger_keeper:can_mutate_keeper ~payload
          with
          | Ok ({ event_id; acceptance }, delivery_id) ->
              let state_str =
                match acceptance with
                | Lane_webhook_ingress_store.Retained -> "retained"
                | Already_retained -> "already_retained"
              in
              respond_no_store ~status:`Accepted request reqd
                (`Assoc [
                  "event_id", `String event_id;
                  "delivery_id", `String delivery_id;
                  "state", `String state_str;
                ])
          | Error Ingress.Binding_not_found ->
              respond_no_store ~status:`Not_found request reqd
                (`Assoc ["error", `String "inbound webhook binding unavailable"])
          | Error Authentication_failed ->
              respond_no_store ~status:`Forbidden request reqd
                (`Assoc ["error", `String "not authorized to trigger this webhook binding"])
          | Error (Invalid_payload detail) ->
              respond_no_store ~status:`Bad_request request reqd
                (`Assoc ["error", `String detail])
          | Error Delivery_conflict ->
              respond_no_store ~status:`Conflict request reqd
                (`Assoc ["error", `String "delivery conflict"])
          | Error Service_unavailable ->
              respond_no_store ~status:`Service_unavailable request reqd
                (`Assoc ["error", `String "webhook credential or storage unavailable; save a signing key first"]))

let parse_tunnel_start_body body =
  let trimmed = String.trim body in
  if trimmed = "" then Ok None
  else
    try
      match Yojson.Safe.from_string trimmed with
      | `Assoc [] -> Ok None
      | `Assoc ["provider", `Null] -> Ok None
      | `Assoc ["provider", `String raw] ->
          (match Server_webhook_tunnel.provider_of_string (String.trim raw) with
           | Some provider -> Ok (Some provider)
           | None -> Error "provider must be cloudflared or tailscale_funnel")
      | _ -> Error "expected empty body or JSON object with optional provider"
    with Yojson.Json_error _ -> Error "invalid tunnel start request JSON"

let max_tunnel_body_bytes = 4_096

let webhook_tunnel_status _state _actor request reqd =
  let payload =
    Systhread_host.run ~label:"webhook-tunnel-status" (fun () ->
      Server_webhook_tunnel.status_json ())
  in
  respond_no_store ~status:`OK request reqd payload

let start_webhook_tunnel _state _actor request reqd =
  let local_target_res = Server_webhook_tunnel.resolve_local_target_origin () in
  H.Request.read_body_async_with_limit reqd ~max_bytes:max_tunnel_body_bytes
    ~on_error:(function
      | H.Request.Too_large _ ->
          respond_no_store ~status:`Payload_too_large request reqd
            (`Assoc ["error", `String "request too large"])
      | Internal _ ->
          respond_no_store ~status:`Bad_request request reqd
            (`Assoc ["error", `String "request body unavailable"]))
    ~on_body:(fun body ->
      match parse_tunnel_start_body body with
      | Error reason ->
          respond_no_store ~status:`Bad_request request reqd (`Assoc ["error", `String reason])
      | Ok provider ->
          (match local_target_res with
           | Error reason ->
               respond_no_store ~status:`Service_unavailable request reqd (`Assoc ["error", `String reason])
           | Ok local_target ->
               let outcome, status =
                 Systhread_host.run ~label:"webhook-tunnel-start" (fun () ->
                   let res = Server_webhook_tunnel.start ?provider ~local_target () in
                   res, Server_webhook_tunnel.status_json ())
               in
               (match outcome with
                | Ok () -> respond_no_store ~status:`OK request reqd status
                | Error err ->
                    let http_status =
                      match err with
                      | Server_webhook_tunnel.Already_starting
                      | Server_webhook_tunnel.Different_provider_running _
                      | Server_webhook_tunnel.Cancelled -> `Conflict
                      | Server_webhook_tunnel.Invalid_local_target _ -> `Bad_request
                      | Server_webhook_tunnel.Binary_not_found _
                      | Server_webhook_tunnel.Start_failed _ -> `Service_unavailable
                    in
                    respond_no_store ~status:http_status request reqd
                      (`Assoc [
                        "error", `String (Server_webhook_tunnel.start_error_to_string err);
                        "tunnel", status;
                      ]))))

let stop_webhook_tunnel _state _actor request reqd =
  let status =
    Systhread_host.run ~label:"webhook-tunnel-stop" (fun () ->
      Server_webhook_tunnel.stop ();
      Server_webhook_tunnel.status_json ())
  in
  respond_no_store ~status:`OK request reqd status

let add_routes router =
  router
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/external-activity" activity
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/lane-addons/webhooks" list_webhooks
  |> Server_route.post (Server_route.Private_token_permission Masc_domain.CanAdmin)
       "/api/v1/lane-addons/webhook-credentials" provision_installation_credential
  |> Server_route.post (Server_route.Private_token_permission Masc_domain.CanAdmin)
       "/api/v1/lane-addons/webhook-poke" poke_inbound_webhook
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/lane-addons/webhook-tunnel" webhook_tunnel_status
  |> Server_route.post (Server_route.Private_token_permission Masc_domain.CanAdmin)
       "/api/v1/lane-addons/webhook-tunnel/start" start_webhook_tunnel
  |> Server_route.post (Server_route.Private_token_permission Masc_domain.CanAdmin)
       "/api/v1/lane-addons/webhook-tunnel/stop" stop_webhook_tunnel
  |> Server_route.prefix_post (Server_route.Self_authenticated Route_access.Signed_addon_webhook) prefix receive
  |> Server_route.prefix_get (Server_route.Tool_actor {tool_name="masc_lane_evidence"}) evidence_path read
