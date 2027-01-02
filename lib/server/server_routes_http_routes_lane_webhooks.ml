module H = Http_server_eio
module Ingress = Lane_webhook_ingress
let prefix = Lane_webhook_config.endpoint_prefix
let evidence_path = "/api/v1/lane-webhook-receipts/"

let reply request reqd status value = Server_no_store.json request reqd ~status value

let failure request reqd status detail = reply request reqd status (Server_refusal.json detail)
let tail ~prefix request =
  let uri = Uri.of_string request.Httpun.Request.target in
  let path = Uri.path uri in
  if Uri.query uri<>[] || not (String.starts_with ~prefix path) then [] else
    String.sub path (String.length prefix) (String.length path-String.length prefix)
    |> String.split_on_char '/'

let receive request reqd =
  match List.map Uri.pct_decode (tail ~prefix request), Server_auth.current_server_state () with
  | _,None -> failure request reqd `Service_unavailable "workspace unavailable"
  | [installation_id;binding_id],Some state when installation_id<>"" && binding_id<>"" ->
      let config = Mcp_server.workspace_config state in
      H.Request.read_body_async_with_limit reqd ~max_bytes:(H.Request.max_body_bytes ())
        ~on_error:(function
          | H.Request.Too_large _ -> failure request reqd `Payload_too_large "request too large"
          | Internal _ -> failure request reqd `Bad_request "request body unavailable")
        ~on_body:(fun body ->
          match Ingress.accept_http ~config ~installation_id ~binding_id ~headers:(Httpun.Headers.to_list request.headers) ~body with
          | Ok (Ingress.Event_retained {event_id;acceptance;handoff=_}) ->
              let status = match acceptance with Lane_webhook_ingress_store.Retained -> "retained" | Already_retained _ -> "already_retained" in
              reply request reqd `Accepted (`Assoc ["event_id",`String event_id;"state",`String status])
          | Ok (Ingress.Slack_acknowledged _ | Ingress.Slack_ssl_check) ->
              H.Response.bytes ~status:`OK ~content_type:"text/plain; charset=utf-8"
                ~headers:["cache-control","no-store"] "" reqd
          | Ok (Ingress.Challenge_response challenge_json) ->
              reply request reqd `OK challenge_json
          | Error Ingress.Binding_not_found -> failure request reqd `Not_found "webhook binding unavailable"
          | Error Authentication_failed -> failure request reqd `Unauthorized "invalid webhook signature"
          | Error (Invalid_payload _) -> failure request reqd `Bad_request "invalid signed webhook payload"
          | Error Declaration_changed -> failure request reqd `Conflict "webhook declaration changed"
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
    | Ok (Some (row,body)) when raw && Lane_webhook_wire.slack_form ~protocol:row.origin.protocol ~body ->
        failure request reqd `Not_found "use decoded Slack receipt"
    | Ok (Some (row,body)) when raw && (match row.context with
        | Lane_webhook_wire.Cloud_event context -> Lane_webhook_cloudevent.mode context = Binary
        | Plain | Github_event _ -> false) ->
        H.Response.bytes ~content_type:"application/octet-stream"
          ~headers:["cache-control","no-store";"x-content-type-options","nosniff";
                    "content-disposition","attachment"] body reqd
    | Ok (Some (_,body)) when raw -> H.Response.bytes ~content_type:"application/json"
        ~headers:["cache-control","no-store";"x-content-type-options","nosniff"] body reqd
    | Ok (Some (row,body)) ->
        (match Lane_webhook_ingress_store.evidence_json ~decode:Lane_webhook_wire.payload row body with
         | Ok value -> reply request reqd `OK (Lane_webhook_activity.enrich_receipt ~config ~row value)
         | Error _ -> failure request reqd `Service_unavailable "webhook evidence unavailable")
    | Ok None -> failure request reqd `Not_found "webhook receipt unavailable"
    | Error _ -> failure request reqd `Service_unavailable "webhook evidence unavailable" in
  match tail ~prefix:evidence_path request with
  | [event_id;"body"] when event_id<>"" -> read_event event_id true
  | [event_id] when event_id<>"" -> read_event event_id false
  | _ -> failure request reqd `Not_found "unknown receipt route"

(* The common GET wrapper has already checked the workspace binding. *)
let read_query request =
  Uri.query (Uri.of_string request.Httpun.Request.target)
  |> List.filter (function
    | ("expected_base_path" | "expected_masc_root"), _ -> false
    | _ -> true)

type activity_scope = Workspace | Personal

let with_activity_scope scope request reqd use =
  let module Access = Server_auth_context in
  let denied () = failure request reqd `Forbidden "activity scope unavailable" in
  match Access.current () with
  | None -> denied ()
  | Some { caller; state = authz } ->
      match scope, caller.binding with
      | Workspace, Auth_gate.Session _ when Access.is_admin_session caller ->
          use authz caller (Keeper_access.visible_keeper_names ~state:authz caller)
      | Personal, Session _ when Auth_gate.is_human_member caller ->
          use authz caller (Keeper_access.owned_keeper_names ~state:authz caller)
      | (Personal | Workspace), (Session _ | Pat _ | Service_credential _ | Player_credential _) ->
          denied ()

type activity_kind = Traffic | Traffic_counts | Latest_traffic | Tool_decisions
type traffic_selection =
  | Visibility of External_activity.webhook_visibility
  | From_receipt of string
  | Full_message of string

(* No receipt exists at a channel check. Project only the current app's
   observation alongside the feed, after applying the private reader set. *)
let with_mention_checks ~base_path ~keepers ~readers page =
  let module Channels = Keeper_slack_channel_names in
  let observation = function
    | External_activity.Installation -> None
    | Keeper { name; _ } ->
      match Channels.last_check ~base_path ~keeper_name:name with
      | None -> None
      | Some check ->
        match Authz_keeper_state.engine_owner keepers name with
        | None | Some (Person _) -> None
        | Some Operator ->
          Some (`Assoc [ "keeper", `String name
                       ; "failed_at", `Float check.failed_at
                       ; "reason", `String (Channels.failure_code check.reason)
                       ; "received_at", (match check.received_at with None -> `Null | Some at -> `Float at) ])
  in
  match List.filter_map observation readers, page with
  | (_ :: _ as checks), `Assoc fields -> `Assoc (("slack_mention_checks", `List checks) :: fields)
  | _ -> page

let unix_second raw =
  match float_of_string_opt raw with
  | Some value when Float.is_finite value && value >= 0. -> Some value
  | Some _ | None -> None

let activity scope kind state _actor request reqd =
  let module A = External_activity in
  let module Access = Server_auth_context in
  let bad_cursor () = failure request reqd `Bad_request "invalid activity cursor" in
  let bad_period () = failure request reqd `Bad_request "invalid activity period" in
  with_activity_scope scope request reqd (fun authz caller names ->
      let read ?period selection before =
        (* Establish the reader set before applying the cursor or page size.
           A shared-pool read grant never adds someone else's Keeper. *)
        let readers = names
          |> List.filter (fun keeper -> Access.can_read_keeper_private ~state:authz caller ~keeper)
          |> List.filter_map (fun name ->
            Keeper_connection_subject.subject_in ~state:authz name
            |> Option.map (fun principal -> A.Keeper { name; principal })) in
        let readers = match scope with Workspace -> A.Installation :: readers | Personal -> readers in
        let config = Mcp_server.workspace_config state in
        let base_path = config.base_path in
        let respond = function
          | Ok json -> reply request reqd `OK json
          | Error A.Invalid_cursor -> bad_cursor ()
          | Error Unavailable -> failure request reqd `Service_unavailable "external activity unavailable" in
        let feed = Result.map (External_activity_message.enrich_page ~base_path) in
        match kind with
        | Traffic_counts ->
            (match selection, period with
             | Visibility webhooks, Some { A.from; until = Some until } when until -. from <= A.longest_count ->
                 respond (A.counts ~webhooks ~from ~until ~base_path ~readers ~before)
             | (Visibility _ | From_receipt _ | Full_message _), (None | Some _) -> bad_period ())
        | Traffic ->
            (match selection, period with
             | Visibility webhooks, Some period ->
                 respond (feed (A.page_in_period ~webhooks ~period ~base_path ~readers ~before))
             | (From_receipt _ | Full_message _), Some _ -> bad_period ()
             | Visibility webhooks, None ->
                 let page = feed (A.page_with_visibility ~webhooks ~base_path ~readers ~before) in
                 respond
                   (match scope, before with
                    | Workspace, None ->
                      Result.map (with_mention_checks ~base_path ~keepers:authz.keepers ~readers) page
                    | Personal, _ | Workspace, Some _ -> page)
             | From_receipt id, None -> respond (feed (A.from_receipt ~id ~base_path ~readers ~before))
             | Full_message id, None ->
                 respond (External_activity_message.full_message ~id ~base_path ~readers))
        | Latest_traffic ->
            (match period with
             | None -> respond (A.latest ~base_path ~readers)
             | Some _ -> bad_period ())
        | Tool_decisions ->
            (match period with
             | None -> respond (A.settlements ~base_path ~readers ~before)
             | Some _ -> bad_period ()) in
      let filtered = match kind with
        | Traffic | Traffic_counts -> true
        | Latest_traffic | Tool_decisions -> false in
      let rec parse before selection bounds = function
        | [] ->
            let selection = Option.value selection ~default:(Visibility A.All) in
            (match bounds with
             | None, None -> read selection before
             | Some from, None -> read ~period:{ A.from; until = None } selection before
             | Some from, (Some until as bound) when from < until ->
                 read ~period:{ A.from; until = bound } selection before
             | (None | Some _), Some _ -> bad_period ())
        | ("before", [id]) :: rest when kind <> Latest_traffic && id <> "" && Option.is_none before ->
            parse (Some id) selection bounds rest
        | (("from" | "until") as bound, [raw]) :: rest when filtered ->
            (match bound, bounds, unix_second raw with
             | "from", (None, until), (Some _ as from) -> parse before selection (from, until) rest
             | "until", (from, None), (Some _ as until) -> parse before selection (from, until) rest
             | _ -> bad_period ())
        | ("from_id", [id]) :: rest when kind = Traffic && id <> "" && Option.is_none selection ->
            parse before (Some (From_receipt id)) bounds rest
        | ("webhooks", [mode]) :: rest when filtered && Option.is_none selection ->
            (match mode with
             | "all" -> parse before (Some (Visibility A.All)) bounds rest
             | "problems" -> parse before (Some (Visibility A.Problems)) bounds rest
             | "hidden" -> parse before (Some (Visibility A.Hidden)) bounds rest
             | _ -> failure request reqd `Bad_request "invalid Webhook visibility")
        | _ -> bad_cursor () in
      match read_query request with
      | [ "message_for", [id] ] when kind = Traffic && id <> "" -> read (Full_message id) None
      | query -> parse None None (None, None) query)

(* Fetch only on explicit expansion. The canonical fold resolves competing
   answers. Never echo free text, a responder's identity or a session id. *)
let answer_selection (answer : Keeper_ask.answer) =
  let kind, choices = match answer.response with
    | Chose { choice_ids } -> "chose", choice_ids
    | Wrote _ -> "wrote", []
    | Skipped -> "skipped", [] in
  `Assoc [ "question_id", `String answer.question_id; "kind", `String kind;
           "choice_ids", `List (List.map (fun id -> `String id) choices) ]

let answer scope state _actor request reqd =
  with_activity_scope scope request reqd (fun authz caller names ->
    let unavailable () = failure request reqd `Not_found "recorded answer unavailable" in
    match read_query request with
    | [ "keeper", [keeper_name]; "ask", [id] ]
    | [ "ask", [id]; "keeper", [keeper_name] ]
      when Keeper_config.validate_name keeper_name && String.trim id <> "" ->
      if not (List.mem keeper_name names &&
              Server_auth_context.can_read_keeper_private ~state:authz caller ~keeper:keeper_name)
      then failure request reqd `Forbidden "activity scope unavailable"
      else
        let base_path = (Mcp_server.workspace_config state).base_path in
        let snapshot = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Keeper_ask_store.rows_result ~base_path ~keeper_name) in
        (match snapshot with
         | Error _ -> failure request reqd `Service_unavailable "answer history unavailable"
         | Ok Missing_log -> unavailable ()
         | Ok (Stored_rows rows) ->
           match List.assoc_opt id rows with
           | None | Some (_, (Keeper_ask.Open | Keeper_ask.Withdrawn_because _)) ->
             unavailable ()
           | Some (ask, Keeper_ask.Answered_by { answers; answered_at; _ }) ->
             if String.equal ask.keeper_name keeper_name && String.equal ask.ask_id id then
               reply request reqd `OK
                 (`Assoc [ "keeper", `String keeper_name; "ask_id", `String id;
                           "asked_at", `Float ask.asked_at; "answered_at", `Float answered_at;
                           "selections", `List (List.map answer_selection answers) ])
             else unavailable ())
    | _ -> failure request reqd `Bad_request "expected one keeper and one ask")

(* An explicit projection. No raw arguments, execution references, output,
   file targets or diagnostic text, even if the tool log gains more fields. *)
let personal_call_json (row : Keeper_tool_call_view.row) =
  let outcome = match row.outcome with
    | Succeeded -> "succeeded" | Deferred -> "deferred" | Failed -> "failed"
    | Unsettled -> "unsettled" | Malformed -> "malformed" in
  `Assoc [ "ts", `Float row.ts; "task_id", Json_encode.string_opt row.task_id;
           "tool", `String row.tool; "outcome", `String outcome;
           "duration_ms", Json_encode.float_opt row.duration_ms ]

let personal_call_page ~keeper_name { Server_keeper_call_window.rows; scanned; health; window } =
  let entries = List.filter_map (fun (row : Keeper_tool_call_view.row) ->
    match row.record_kind with
    | Keeper_tool_call_row.Tool_call -> Some (personal_call_json row)
    | Lifecycle_event -> None) rows in
  `Assoc ([ "schema", `String "masc.personal_tool_activity.v1";
            "keeper", `String keeper_name; "health", `String health;
            "scanned", `Int scanned; "entries", `List entries ] @ window)

let personal_calls state _actor request reqd =
  let module Calls = Keeper_tool_call_view in
  with_activity_scope Personal request reqd (fun authz caller names ->
    let bad () = failure request reqd `Bad_request "expected one keeper, a valid limit and a whole period" in
    let rec parse keeper limit = function
      | ("keeper", [name]) :: rest when Option.is_none keeper && Keeper_config.validate_name name ->
          parse (Some name) limit rest
      | ("limit", [raw]) :: rest when Option.is_none limit ->
          (match int_of_string_opt raw with
           | Some n when n > 0 && n <= Calls.max_limit -> parse keeper (Some n) rest
           | None | Some _ -> bad ())
      | (("from" | "until" | "turn_ref" | "selection"), _) :: rest -> parse keeper limit rest
      | _ :: _ -> bad ()
      | [] ->
          match keeper, Server_keeper_call_window.parse request with
          | None, _ -> bad ()
          | Some _, Error detail ->
              let code = Server_refusal.Code.(Keeper_read Invalid_activity_window) in
              reply request reqd (Server_refusal.Code.default_status code) (Server_refusal.json ~code detail)
          | Some keeper_name, Ok selection ->
              if not (List.mem keeper_name names &&
                      Server_auth_context.can_read_keeper_private ~state:authz caller ~keeper:keeper_name)
              then failure request reqd `Forbidden "activity scope unavailable"
              else
                let config = Mcp_server.workspace_config state in
                let limit = Option.value limit ~default:Calls.default_limit in
                let result = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                  Server_keeper_call_window.read ~config ~keeper_name ~limit selection
                  |> Result.map (personal_call_page ~keeper_name)) in
                match result with
                | Ok json -> reply request reqd `OK json
                | Error Missing_turn -> failure request reqd `Not_found "turn unavailable"
                | Error (Unavailable _) -> failure request reqd `Service_unavailable "tool activity unavailable"
    in
    parse None None (read_query request))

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
                Lane_webhook_config.endpoint_path ~installation_id:d.id ~binding_id:item.id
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
          "deliver_when", Lane_webhook_condition.to_json item.deliver_when;
          "turn_context", Option.fold ~none:`Null ~some:Lane_webhook_turn_context.to_json item.turn_context;
          "fork", Option.fold ~none:`Null ~some:Lane_webhook_config.fork_to_json item.fork;
          "event_key", Option.fold ~none:(`List []) ~some:Lane_webhook_event_key.to_json item.event_key;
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
    "source_revision", `String (Agent_core_sha256.to_hex d.source_revision);
    "enabled", `Bool d.enabled;
    "operator_authority", `Bool operator_authority;
    "forbids_binding_sources", `Bool forbids_binding_sources;
    "forbids_binding_records", `Bool forbids_binding_records;
    "allow_dynamic_ports", `Bool allow_dynamic_ports;
    "available_outputs", `List (List.map (fun s -> `String s) available_outputs);
    "available_actions", `List (List.map (fun s -> `String s) available_actions);
    "bindings", `List bindings;
  ]

let list_webhooks state _actor request reqd =
  let query = read_query request in
  let filter_result =
    match query with
    | [] -> Ok None
    | ["installation_id", [id]] when String.trim id <> "" -> Ok (Some id)
    | _ :: _ -> Error "invalid installation_id query parameter"
  in
  match filter_result with
  | Error detail -> Server_no_store.json_with_cors ~status:`Bad_request request reqd (Server_refusal.json detail)
  | Ok installation_filter ->
      let config = Mcp_server.workspace_config state in
      let base_path = config.Workspace.base_path in
      let resolved = Config_dir_resolver.resolve_for_base_path ~base_path in
      let can_provision_installation =
        match Server_auth_context.current () with
        | Some { caller; _ } -> Server_auth_context.is_admin_session caller
        | None -> Server_auth.request_credential_standing () = Server_auth.Operator_credential
      in
      let can_provision_keeper = Server_auth_gate_wrappers.caller_mutates_keeper in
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
      Server_no_store.json_with_cors ~status:`OK request reqd
        (`Assoc [
          "complete", `Bool snapshot.complete;
          "declarations", `List declarations;
        ])

let max_credential_body_bytes = 65_536

let provision_installation_credential state _actor request reqd =
  H.Request.read_body_async_with_limit reqd ~max_bytes:max_credential_body_bytes
    ~on_error:(function
      | H.Request.Too_large _ ->
          Server_no_store.json_with_cors ~status:`Payload_too_large request reqd
            (`Assoc ["error", `String "request too large"])
      | Internal _ ->
          Server_no_store.json_with_cors ~status:`Bad_request request reqd
            (`Assoc ["error", `String "request body unavailable"]))
    ~on_body:(fun body ->
      match Server_keeper_webhook_credentials.parse body with
      | Error reason ->
          Server_no_store.json_with_cors ~status:`Bad_request request reqd (`Assoc ["error", `String reason])
      | Ok {installation_id; binding_id; expected_source_revision; key; mode} ->
          let config = Mcp_server.workspace_config state in
          match
            Lane_webhook_binding.provision_installation
              ~mode ~config ~installation_id ~binding_id ~expected_source_revision ~key
          with
          | Ok () ->
              Lane_addon_configuration_pass.nudge_configuration ~config;
              Server_no_store.json_with_cors ~status:`OK request reqd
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
                | Declaration_changed | Credential_exists -> `Conflict, Lane_webhook_grant.error_to_string error
                | Storage_unavailable -> `Service_unavailable, Lane_webhook_grant.error_to_string error
              in
              Server_no_store.json_with_cors ~status request reqd
                (Server_keeper_webhook_credentials.error_json ~detail error))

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
        let allowed = ["installation_id"; "binding_id"; "expected_source_revision"; "payload"] in
        if not unique || List.exists (fun k -> not (List.mem k allowed)) names then
          Error "expected installation_id, binding_id and optional expected_source_revision and payload"
        else
          let* installation_id = text fields "installation_id" in
          let* binding_id = text fields "binding_id" in
          let* expected_source_revision =
            if List.mem_assoc "expected_source_revision" fields then
              let* revision = text fields "expected_source_revision" in
              Result.map Option.some (Lane_addon_declaration.source_revision_of_text revision)
            else Ok None in
          let payload =
            match List.assoc_opt "payload" fields with
            | None | Some `Null -> default_payload
            | Some value -> value
          in
          Ok (installation_id, binding_id, expected_source_revision, payload)
    | _ -> Error "poke request requires a JSON object"
  with Yojson.Json_error _ -> Error "invalid poke request JSON"

let poke_inbound_webhook state _actor request reqd =
  H.Request.read_body_async_with_limit reqd ~max_bytes:max_credential_body_bytes
    ~on_error:(function
      | H.Request.Too_large _ ->
          Server_no_store.json_with_cors ~status:`Payload_too_large request reqd
            (`Assoc ["error", `String "request too large"])
      | Internal _ ->
          Server_no_store.json_with_cors ~status:`Bad_request request reqd
            (`Assoc ["error", `String "request body unavailable"]))
    ~on_body:(fun body ->
      match parse_poke_body body with
      | Error reason ->
          Server_no_store.json_with_cors ~status:`Bad_request request reqd (`Assoc ["error", `String reason])
      | Ok (installation_id, binding_id, expected_source_revision, payload) ->
          let config = Mcp_server.workspace_config state in
          match
            Ingress.poke ~config ~installation_id ~binding_id ~expected_source_revision
              ~can_trigger_keeper:Server_auth_gate_wrappers.caller_mutates_keeper ~payload
          with
          | Ok { event_id; acceptance; handoff } ->
              let state_str =
                match acceptance with
                | Lane_webhook_ingress_store.Retained -> "retained"
                | Already_retained _ -> "already_retained"
              in
              Server_no_store.json_with_cors ~status:`Accepted request reqd
                (`Assoc [
                  "event_id", `String event_id;
                  "state", `String state_str;
                  "offered", `Bool (match handoff with Lane_webhook_ingress_store.Offer -> true | Keep -> false);
                ])
          | Error Ingress.Binding_not_found ->
              Server_no_store.json_with_cors ~status:`Not_found request reqd
                (`Assoc ["error", `String "inbound webhook binding unavailable"])
          | Error Authentication_failed ->
              Server_no_store.json_with_cors ~status:`Forbidden request reqd
                (`Assoc ["error", `String "not authorized to trigger this webhook binding"])
          | Error (Invalid_payload detail) ->
              Server_no_store.json_with_cors ~status:`Bad_request request reqd
                (`Assoc ["error", `String detail])
          | Error Declaration_changed ->
              Server_no_store.json_with_cors ~status:`Conflict request reqd
                (`Assoc ["code", `String "declaration_changed"; "error", `String "webhook declaration changed"])
          | Error Delivery_conflict ->
              Server_no_store.json_with_cors ~status:`Conflict request reqd
                (`Assoc ["error", `String "delivery conflict"])
          | Error Service_unavailable ->
              Server_no_store.json_with_cors ~status:`Service_unavailable request reqd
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
  Server_no_store.json_with_cors ~status:`OK request reqd payload

let start_webhook_tunnel _state _actor request reqd =
  H.Request.read_body_async_with_limit reqd ~max_bytes:max_tunnel_body_bytes
    ~on_error:(function
      | H.Request.Too_large _ ->
          Server_no_store.json_with_cors ~status:`Payload_too_large request reqd
            (`Assoc ["error", `String "request too large"])
      | Internal _ ->
          Server_no_store.json_with_cors ~status:`Bad_request request reqd
            (`Assoc ["error", `String "request body unavailable"]))
    ~on_body:(fun body ->
      match parse_tunnel_start_body body with
      | Error reason ->
          Server_no_store.json_with_cors ~status:`Bad_request request reqd (`Assoc ["error", `String reason])
      | Ok provider ->
          (match Server_webhook_listener.ensure ~receive with
           | Error reason ->
               Server_no_store.json_with_cors ~status:`Service_unavailable request reqd (`Assoc ["error", `String reason])
           | Ok local_target ->
               let outcome, status =
                 Systhread_host.run ~label:"webhook-tunnel-start" (fun () ->
                   let res = Server_webhook_tunnel.start ?provider ~local_target () in
                   res, Server_webhook_tunnel.status_json ())
               in
               (match outcome with
                | Ok () -> Server_no_store.json_with_cors ~status:`OK request reqd status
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
                    Server_no_store.json_with_cors ~status:http_status request reqd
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
  Server_no_store.json_with_cors ~status:`OK request reqd status

let caller_mutable_keepers config =
  let candidates =
    match Server_auth_context.current () with
    | Some { caller; state = authz } ->
        Keeper_access.visible_keeper_names ~state:authz caller
    | None ->
        if Server_auth.request_credential_standing () = Server_auth.Operator_credential then
          Systhread_host.run ~label:"webhook-keeper-inventory" (fun () ->
            let persisted =
              match Keeper_meta_store.keeper_names_result config with
              | Ok names -> names
              | Error _ -> []
            in
            let configured = Keeper_meta_store.configured_keeper_names config in
            List.sort_uniq String.compare (persisted @ configured))
        else []
  in
  List.filter Server_auth_gate_wrappers.caller_mutates_keeper candidates

let remote_webhook_targets state _actor request reqd =
  let query = read_query request in
  let parse_query =
    let rec loop proto keeper = function
      | [] ->
          (match proto with
           | None -> Error "protocol query parameter is required"
           | Some raw ->
               (match Lane_webhook_config.protocol_of_string (String.trim raw) with
                | Ok protocol -> Ok (protocol, keeper)
                | Error _ -> Error "unsupported webhook protocol"))
      | ("protocol", [raw]) :: rest when proto = None && String.trim raw <> "" ->
          loop (Some raw) keeper rest
      | ("keeper", [raw]) :: rest when keeper = None && String.trim raw <> "" ->
          loop proto (Some (String.trim raw)) rest
      | _ :: _ -> Error "invalid query parameters for remote webhook targets"
    in
    loop None None query
  in
  match parse_query with
  | Error detail -> Server_no_store.json_with_cors ~status:`Bad_request request reqd (Server_refusal.json detail)
  | Ok (protocol, linear_keeper_for_teams) ->
      let config = Mcp_server.workspace_config state in
      let keepers = caller_mutable_keepers config in
      let payload =
        Server_webhook_remote_register.targets_json
          ~config ~protocol ~keepers ~linear_keeper_for_teams ()
      in
      Server_no_store.json_with_cors ~status:`OK request reqd payload

type parsed_remote_register =
  | Register_github of {
      installation_id : string;
      binding_id : string;
      expected_source_revision : Agent_core_sha256.t;
      request : Server_webhook_remote_register.github_request;
    }
  | Register_linear of {
      installation_id : string;
      binding_id : string;
      expected_source_revision : Agent_core_sha256.t;
      request : Server_webhook_remote_register.linear_request;
    }

let parse_remote_register_body body =
  let open Result.Syntax in
  let required_string fields name =
    match List.assoc_opt name fields with
    | Some (`String v) when String.trim v <> "" -> Ok (String.trim v)
    | Some _ | None -> Error (name ^ " requires a nonempty string")
  in
  let optional_string fields name =
    match List.assoc_opt name fields with
    | None | Some `Null -> Ok None
    | Some (`String v) when String.trim v <> "" -> Ok (Some (String.trim v))
    | Some (`String _) -> Ok None
    | Some _ -> Error (name ^ " must be a string or null")
  in
  let optional_string_list fields name =
    match List.assoc_opt name fields with
    | None | Some `Null -> Ok []
    | Some (`List items) ->
        let rec collect acc = function
          | [] -> Ok (List.rev acc)
          | `String s :: rest -> collect (s :: acc) rest
          | _ :: _ -> Error (name ^ " must be an array of strings")
        in
        collect [] items
    | Some _ -> Error (name ^ " must be an array of strings")
  in
  try
    match Yojson.Safe.from_string body with
    | `Assoc fields ->
        let names = List.map fst fields in
        let unique = List.length names = List.length (List.sort_uniq String.compare names) in
        if not unique then Error "duplicate JSON fields are not allowed"
        else
          let* provider = required_string fields "provider" in
          let* installation_id = required_string fields "installation_id" in
          let* binding_id = required_string fields "binding_id" in
          let* expected_source_revision = required_string fields "expected_source_revision" in
          let* expected_source_revision =
            Lane_addon_declaration.source_revision_of_text expected_source_revision in
          (match provider with
           | "github" ->
               let allowed =
                 [ "provider"; "installation_id"; "binding_id"; "expected_source_revision"
                 ; "repo_slug"; "credential_kind"; "credential_keeper"; "events" ]
               in
               if List.exists (fun k -> not (List.mem k allowed)) names then
                 Error "unexpected field in GitHub remote registration request"
               else
                 let* repo_slug = required_string fields "repo_slug" in
                 let* cred_kind = required_string fields "credential_kind" in
                 let* cred_keeper = optional_string fields "credential_keeper" in
                 let* credential =
                   match cred_kind, cred_keeper with
                   | "repositories_token", None ->
                       Ok Server_webhook_remote_register.Repositories_token
                   | "repositories_token", Some _ ->
                       Error "credential_keeper must be omitted for repositories_token"
                   | "keeper", Some k ->
                       Ok (Server_webhook_remote_register.Keeper_identity k)
                   | "keeper", None ->
                       Error "credential_keeper is required when credential_kind is keeper"
                   | _, (Some _ | None) ->
                       Error "credential_kind must be repositories_token or keeper"
                 in
                 let+ events = optional_string_list fields "events" in
                 Register_github {
                   installation_id;
                   binding_id;
                   expected_source_revision;
                   request = { repo_slug; events; credential };
                 }
           | "linear" ->
               let allowed =
                 [ "provider"; "installation_id"; "binding_id"; "expected_source_revision"
                 ; "credential_keeper"; "team_id"; "all_public_teams"; "resource_types"; "label" ]
               in
               if List.exists (fun k -> not (List.mem k allowed)) names then
                 Error "unexpected field in Linear remote registration request"
               else
                 let* keeper = required_string fields "credential_keeper" in
                 let* team_id =
                   match List.assoc_opt "team_id" fields with
                   | None | Some `Null -> Ok None
                   | Some _ ->
                       let+ id = required_string fields "team_id" in
                       Some id
                 in
                 let* all_public_teams =
                   match List.assoc_opt "all_public_teams" fields with
                   | None | Some `Null -> Ok (Option.is_none team_id)
                   | Some (`Bool b) -> Ok b
                   | Some _ -> Error "all_public_teams must be a boolean"
                 in
                 let* scope = Server_webhook_remote_register.linear_scope ~team_id ~all_public_teams in
                 let* resource_types = optional_string_list fields "resource_types" in
                 let+ label = optional_string fields "label" in
                 Register_linear {
                   installation_id;
                   binding_id;
                   expected_source_revision;
                   request = { keeper; scope; resource_types; label };
                 }
           | _ -> Error "provider must be github or linear")
    | _ -> Error "remote registration request requires a JSON object"
  with Yojson.Json_error _ -> Error "invalid remote registration JSON"

let max_remote_register_body_bytes = 16_384

let register_remote_webhook state _actor request reqd =
  H.Request.read_body_async_with_limit reqd ~max_bytes:max_remote_register_body_bytes
    ~on_error:(function
      | H.Request.Too_large _ ->
          Server_no_store.json_with_cors ~status:`Payload_too_large request reqd
            (`Assoc ["error", `String "request too large"])
      | Internal _ ->
          Server_no_store.json_with_cors ~status:`Bad_request request reqd
            (`Assoc ["error", `String "request body unavailable"]))
    ~on_body:(fun body ->
      match parse_remote_register_body body with
      | Error reason ->
          Server_no_store.json_with_cors ~status:`Bad_request request reqd (`Assoc ["error", `String reason])
      | Ok parsed ->
          let config = Mcp_server.workspace_config state in
          let result =
            match parsed with
            | Register_github { installation_id; binding_id; expected_source_revision; request = gh_req } ->
                Server_webhook_remote_register.register_github
                  ~config ~installation_id ~binding_id ~expected_source_revision
                  ~allow_keeper:Server_auth_gate_wrappers.caller_mutates_keeper ~request:gh_req ()
            | Register_linear { installation_id; binding_id; expected_source_revision; request = lin_req } ->
                Server_webhook_remote_register.register_linear
                  ~config ~installation_id ~binding_id ~expected_source_revision
                  ~allow_keeper:Server_auth_gate_wrappers.caller_mutates_keeper ~request:lin_req ()
          in
          match result with
          | Ok receipt ->
              Server_no_store.json_with_cors ~status:`Created request reqd
                (Server_webhook_remote_register.receipt_to_json receipt)
          | Error err ->
              let http_status, extra_fields =
                match err with
                | Server_webhook_remote_register.Invalid_request _ -> `Bad_request, []
                | Server_webhook_remote_register.Public_https_required _ -> `Conflict, ["code", `String "public_https_required"]
                | Server_webhook_remote_register.Declaration_changed -> `Conflict, ["code", `String "declaration_changed"]
                | Server_webhook_remote_register.Duplicate_webhook _ -> `Conflict, ["code", `String "duplicate_webhook"]
                | Server_webhook_remote_register.Forbidden _ -> `Forbidden, []
                | Server_webhook_remote_register.Binding_error _ -> `Conflict, []
                | Server_webhook_remote_register.Credential_unavailable _ -> `Service_unavailable, []
                | Server_webhook_remote_register.Github_creation_unconfirmed { status; _ } ->
                    `Bad_gateway, ["code", `String "registration_unconfirmed"; "remote_status", `Int status]
                | Server_webhook_remote_register.Remote_rejected { status; _ } ->
                    `Bad_gateway, ["remote_status", `Int status]
                | Server_webhook_remote_register.Transport_failed _ -> `Bad_gateway, []
              in
              Server_no_store.json_with_cors ~status:http_status request reqd
                (`Assoc (("error", `String (Server_webhook_remote_register.register_error_to_string err)) :: extra_fields)))

let add_routes router =
  router
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/external-activity" (activity Workspace Traffic)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanReadState)
       "/api/v1/external-activity/mine" (activity Personal Traffic)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/external-activity/counts" (activity Workspace Traffic_counts)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanReadState)
       "/api/v1/external-activity/mine/counts" (activity Personal Traffic_counts)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/external-activity/latest" (activity Workspace Latest_traffic)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanReadState)
       "/api/v1/external-activity/mine/latest" (activity Personal Latest_traffic)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/external-activity/decisions" (activity Workspace Tool_decisions)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanReadState)
       "/api/v1/external-activity/mine/decisions" (activity Personal Tool_decisions)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/external-activity/answer" (answer Workspace)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanReadState)
       "/api/v1/external-activity/mine/answer" (answer Personal)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanReadState)
       "/api/v1/external-activity/mine/calls" personal_calls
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
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/lane-addons/webhook-remote/targets" remote_webhook_targets
  |> Server_route.post (Server_route.Private_token_permission Masc_domain.CanAdmin)
       "/api/v1/lane-addons/webhook-remote/register" register_remote_webhook
  |> Server_route.prefix_post (Server_route.Self_authenticated Route_access.Signed_addon_webhook) prefix receive
  |> Server_route.prefix_get (Server_route.Tool_actor {tool_name="masc_lane_evidence"}) evidence_path read
