(** HTTP routes for the Channel Gate.

    Provides [/api/v1/gate/*] endpoints for external channel consumers
    (Discord bots, Telegram bots, etc.) to interact with keepers.

    Mutation endpoints use Bearer token auth via [with_tool_auth]. Public
    monitoring surfaces stay on [with_ready_read_signed_in], but their JSON responses
    only emit CORS headers for same-origin or explicitly allowlisted local
    dev origins.

    @since 2.217.0 *)

open Server_auth
open Server_utils

module Http = Http_server_eio

(** POST /api/v1/gate/message

    Accept an inbound message from an external channel,
    route it to the named keeper, return the response.

    Request body:
    {[
      {
        "channel": "discord",
        "channel_user_id": "123456789",
        "channel_user_name": "user#1234",
        "channel_workspace_id": "987654321",
        "destination_id": "luna",
        "content": "What is the project status?",
        "idempotency_key": "discord-msg-abc123",
        "metadata": {}
      }
    ]}

    Response (success):
    {[
      {
        "ok": true,
        "destination_id": "luna",
        "reply": "The project is on track...",
        "turn_stats": { "model_used": null, "duration_ms": 1234, "tokens_used": 567 }
      }
    ]}

    Response (accepted while keeper is busy):
    {[
      {
        "ok": true,
        "destination_id": "luna",
        "reply": "luna is busy; your message is queued (request_id=luna-abc123).",
        "turn_stats": { "model_used": null, "duration_ms": 8, "tokens_used": 0 },
        "message_request": {
          "request_id": "luna-abc123",
          "destination_type": "keeper",
          "destination_id": "luna",
          "channel": "discord",
          "actor_id": "123456789",
          "status": "queued",
          "modalities": ["text"],
          "transport": "discord",
          "metadata": { "status_source": "keeper_msg_async" }
        }
      }
    ]}

    Response (error):
    {[ { "ok": false, "error": "destination_id is required" } ]}
*)
(** Map typed gate_error to HTTP status code. *)
let http_status_of_gate_error : Channel_gate.gate_error -> Httpun.Status.t = function
  | Validation _ -> `Bad_request
  | Keeper_error _ -> `Bad_gateway
  | Dispatch_unavailable -> `Service_unavailable
  | Internal _ -> `Internal_server_error

let http_status_of_outbound (out : Channel_gate.outbound_message) : Httpun.Status.t =
  match out.message_request with
  | Some
      { status =
          ( Gate_protocol.Accepted
          | Gate_protocol.Queued
          | Gate_protocol.Running )
      ; _
      } ->
      `Accepted
  | None
  | Some
      { status =
          ( Gate_protocol.Acceptance_uncertain
          | Gate_protocol.Done
          | Gate_protocol.Failed
          | Gate_protocol.Lost
          | Gate_protocol.Cancelled )
      ; _
      } ->
      `OK

let metric_context_of_json json =
  let field key =
    Json_util.get_string json key
    |> Option.value ~default:""
    |> String.trim
  in
  let channel =
    match field "channel" with
    | "" -> "unknown"
    | value -> String.lowercase_ascii (String.trim value)
  in
  (channel, field "channel_workspace_id", field "keeper_name")

let record_validation_error_metric_of_json ~duration_ms ?json message =
  match json with
  | None ->
    Channel_gate_metrics.record_attempt
      ~channel:"unknown"
      ~workspace_id:""
      ~keeper:""
      ~duration_ms
      (Channel_gate_metrics.Validation_error message)
  | Some json ->
    let channel, workspace_id, keeper = metric_context_of_json json in
    Channel_gate_metrics.record_attempt
      ~channel
      ~workspace_id
      ~keeper
      ~duration_ms
      (Channel_gate_metrics.Validation_error message)

let record_validation_error_metric ~duration_ms body_str message =
  let json =
    try Some (Yojson.Safe.from_string body_str)
    with Yojson.Json_error _ -> None
  in
  record_validation_error_metric_of_json ~duration_ms ?json message

let record_internal_error_metric ~duration_ms ?msg exn =
  match msg with
  | Some (msg : Channel_gate.inbound_message) ->
      Channel_gate_metrics.record_internal_error_exn
        ~channel:msg.channel
        ~workspace_id:msg.channel_workspace_id
        ~keeper:msg.keeper_name
        ~duration_ms exn
  | None ->
      Channel_gate_metrics.record_internal_error_exn
        ~channel:"unknown"
        ~workspace_id:""
        ~keeper:""
        ~duration_ms exn

let request_elapsed_ms request_started =
  Keeper_timing.elapsed_duration_ms ~start_time:request_started
    ~end_time:(Unix.gettimeofday ())

let handle_gate_message ~clock state request reqd =
  Http.Request.read_body_async reqd (fun body_str ->
    let request_started = Unix.gettimeofday () in
    let workspace_scope = Mcp_server.workspace_scope state in
    let dispatch =
      Gate_keeper_backend.dispatch
        ~clock
        ~config:workspace_scope.config
    in
    let parsed_msg = ref None in
    let result =
      try
        let json = Yojson.Safe.from_string body_str in
        match Channel_gate.inbound_of_json json with
        | Error e ->
            let duration_ms = request_elapsed_ms request_started in
            record_validation_error_metric_of_json ~duration_ms ~json e;
            Error (Channel_gate.Validation Channel_gate.Empty_content, e)
        | Ok msg ->
            parsed_msg := Some msg;
            (match Channel_gate.handle_inbound ~dispatch msg with
            | Ok out -> Ok out
            | Error gate_err ->
                Error (gate_err, Channel_gate.gate_error_to_string gate_err))
      with
      | Yojson.Json_error _e ->
          let duration_ms = request_elapsed_ms request_started in
          record_validation_error_metric_of_json ~duration_ms "invalid json";
          Error (Channel_gate.Validation Channel_gate.Empty_content, "invalid json")
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn ->
          (* Log details server-side, return generic message to client *)
          let duration_ms = request_elapsed_ms request_started in
          record_internal_error_metric ~duration_ms ?msg:!parsed_msg exn;
          Log.Misc.error "channel_gate internal error: %s" (Printexc.to_string exn);
          Error (Channel_gate.Internal "", "internal error")
    in
    match result with
    | Ok out ->
        let status = http_status_of_outbound out in
        respond_json_value_with_cors ~status request reqd
          (Channel_gate.outbound_to_json out)
    | Error (gate_err, client_msg) ->
        let status = http_status_of_gate_error gate_err in
        respond_json_value_with_cors ~status request reqd
          (Channel_gate.error_json client_msg)
  )

(** GET /api/v1/gate/events?channel=<channel>&keeper=<keeper>&workspace_id=<workspace>&limit=<n>

    Recent connector event snapshot for dashboard/ops surfaces.
    Returns newest-first gate attempts with optional filters.
    [limit] defaults to 50 and is clamped to [1..Channel_gate_metrics.max_recent_events]. *)
let handle_gate_events _state request reqd =
  let limit =
    int_query_param request "limit" ~default:50
    |> fun value -> max 1 (min Channel_gate_metrics.max_recent_events value)
  in
  let trim_filter key =
    match query_param request key |> Option.map String.trim with
    | Some value when value <> "" -> Some value
    | _ -> None
  in
  let json =
    Channel_gate_metrics.events_json
      ?channel:(trim_filter "channel")
      ?keeper:(trim_filter "keeper")
      ?workspace_id:(trim_filter "workspace_id")
      ~limit ()
  in
  respond_public_read_json_value ~status:`OK request reqd json

(** GET /api/v1/gate/health

    Simple health check for the gate layer. *)
let handle_gate_health _state request reqd =
  respond_public_read_json_value ~status:`OK request reqd
    (`Assoc [ ("ok", `Bool true); ("service", `String "channel_gate") ])

(** GET /api/v1/gate/status

    Per-channel connector metrics: message counts, last activity,
    average latency, error counts.  Public read. *)
let handle_gate_status _state request reqd =
  let json = Channel_gate_metrics.snapshot_json () in
  respond_public_read_json_value ~status:`OK request reqd json

(** GET /api/v1/gate/connectors

    Generic connector descriptor surface for dashboard/ops consumers.
    The gate advertises which connectors exist and their current runtime
    snapshots without requiring the caller to hardcode vendor-specific
    knowledge.  Delegates to {!Channel_gate_connector.connectors_json}. *)
let handle_gate_connectors _state request reqd =
  let audit_limit =
    int_query_param request "audit_limit" ~default:10
    |> fun value -> max 1 (min 50 value)
  in
  let json = Channel_gate_connector.connectors_json ~audit_limit () in
  respond_public_read_json_value ~status:`OK request reqd json

(** Operator-only, paged ID-to-name directory. Connector status remains
    public and aggregate-only. The names every Keeper saw, private channels
    included, carry no record of who saw them, so only the operator who binds
    channels reads the list (RFC
    the-whole-connector-name-list-is-the-operators-and-a-shared-app-keeper-names-only-its-own-channels
    D1). Existing name rows predate workspace scoping,
    so the response labels that provenance instead of attributing them to the
    currently authenticated Slack workspace. *)
let handle_gate_connector_names state request reqd =
  let connector =
    match Option.map String.trim (query_param request "name") with
    | Some name when not (String.equal name "") ->
        Some (String.lowercase_ascii name)
    | Some _ | None -> None
  in
  let scope =
    match Option.map String.trim (query_param request "scope") with
    | Some "channel" -> Ok (Keeper_connector_names.Channel, "channel")
    | Some "person" -> Ok (Keeper_connector_names.Person, "person")
    | Some "server" -> Ok (Keeper_connector_names.Server, "server")
    | Some unknown -> Error ("unknown scope: " ^ unknown)
    | None -> Error "scope is required"
  in
  match connector, scope with
  | None, _ ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "name is required")
  | Some connector, Error detail ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json detail)
  | Some connector, Ok (scope, scope_label) ->
      (match Channel_gate_connector.find connector with
       | None ->
           respond_json_value_with_cors ~status:`Not_found request reqd
             (Channel_gate.error_json ("unknown connector: " ^ connector))
       | Some _ ->
           let offset = int_query_param request "offset" ~default:0 |> max 0 in
           let after_id =
             match query_param request "after_id" with
             | Some value ->
               let value = String.trim value in
               if String.equal value "" then None else Some value
             | None -> None
           in
           let limit =
             int_query_param request "limit"
               ~default:Keeper_connector_names.default_page_limit
             |> max 1
             |> min Keeper_connector_names.max_page_limit
           in
           let base_dir = (Mcp_server.workspace_config state).base_path in
           let exact_ids =
             match query_param request "ids", query_param request "id" with
             | Some raw, _ ->
               raw
               |> String.split_on_char ','
               |> List.map String.trim
               |> List.filter (fun value -> not (String.equal value ""))
               |> List.sort_uniq String.compare
             | None, Some raw ->
               let id = String.trim raw in
               if String.equal id "" then [] else [ id ]
             | None, None -> []
           in
           if List.length exact_ids > 100
           then
             respond_json_value_with_cors ~status:`Bad_request request reqd
               (Channel_gate.error_json "ids accepts at most 100 values")
           else
             let entries =
               match exact_ids with
               | [] -> Keeper_connector_names.entries ~base_dir ~connector ~scope
               | ids ->
                 List.filter_map
                   (fun id ->
                     Option.map
                       (fun name -> id, name)
                       (Keeper_connector_names.recall ~base_dir ~connector ~scope ~id))
                   ids
             in
             let { Keeper_connector_names.total; mappings; next_after_id; has_more } =
               Keeper_connector_names.page entries ~offset ~after_id ~limit
             in
             let workspace_ids =
               if String.equal connector Channel_gate_slack_state.connector_id
               then Slack_apps.open_workspace_ids ()
               else []
             in
             respond_json_value_with_cors ~status:`OK request reqd
               (`Assoc
                 [ "connector_id", `String connector
                 ; "kind", `String scope_label
                 ; "mapping_scope", `String "unscoped_historical"
                 ; ( "workspace_ids"
                   , `List (List.map (fun value -> `String value) workspace_ids) )
                 ; "path", `String (Keeper_connector_names.path ~base_dir ~connector ~scope)
                 ; "offset", `Int offset
                 ; "limit", `Int limit
                 ; "total", `Int total
                 ; ( "after_id"
                   , match after_id with Some value -> `String value | None -> `Null )
                 ; ( "next_after_id"
                   , match next_after_id with
                     | Some value -> `String value
                     | None -> `Null )
                 ; "has_more", `Bool has_more
                 ; ( "mappings"
                   , `List
                       (List.map
                          (fun (id, name) ->
                             `Assoc [ "id", `String id; "name", `String name ])
                          mappings) )
                 ]))

(** GET /api/v1/gate/connector/status?name=<connector>&audit_limit=<n>

    Generic connector status. [name=<connector>] is the only accepted form;
    the [channel=<connector>] spelling it replaced is not read. *)
let resolve_connector_status_name ?name () =
  match Option.map String.trim name with
  | Some name when name <> "" -> Some (String.lowercase_ascii name)
  | _ -> None

let handle_gate_connector_status _state request reqd =
  let connector_name =
    resolve_connector_status_name ?name:(query_param request "name") ()
  in
  match connector_name with
  | None | Some "" ->
      respond_public_read_json_value ~status:`Bad_request request reqd
        (Channel_gate.error_json "name or channel is required")
  | Some name -> (
      match Channel_gate_connector.find name with
      | None ->
          respond_public_read_json_value ~status:`Not_found request reqd
            (Channel_gate.error_json ("unknown connector: " ^ name))
      | Some (module C) ->
          let audit_limit =
            int_query_param request "audit_limit" ~default:10
            |> fun value -> max 1 (min 50 value)
          in
          respond_public_read_json_value ~status:`OK request reqd
            (C.status_json ~audit_limit ()))

let gate_keeper_ctx ?config ~sw ~clock state =
  let config = match config with
    | Some config -> config
    | None -> Mcp_server.workspace_config state in
  {
    Keeper_tool_surface.config = config;
    agent_name = "gate:connector";
    sw;
    clock;
    proc_mgr = state.Mcp_server.proc_mgr;
    net = state.Mcp_server.net;
    publication_recovery_provider =
      Mcp_server.publication_recovery_availability_provider state;
  }

(* Typed existence from the meta layer. The previous version ran the whole
   masc_keeper_status dispatch and re-derived the store's [Ok None] by
   substring-matching "keeper not found" in the rendered error — a phrase
   its producers spell two ways, so a wording change silently turned 404
   into 502. Invalid names now read as [Ok false] (404)
   instead of surfacing a resolver error. *)
let keeper_exists ~config keeper_name =
  Keeper_status_detail.keeper_exists_config ~config keeper_name

let keeper_tool_response ~project ~tool_name (result : Keeper_tool_surface.tool_result option) =
  match result with
  | Some (Tool_result.Completed output) -> (
      try
        (* Both Keeper read tools already produce structured data. Rendering
           it to text and parsing it again only repeats work on every read. *)
        let json = project output.data in
        `OK, json
      with
      | Yojson.Json_error err ->
          Log.Misc.error "channel_gate %s projection failed: %s"
            tool_name err;
          `Internal_server_error, Channel_gate.error_json "internal error" )
  | Some ((Tool_result.Failed _ | Tool_result.Deferred _) as result) ->
      (* Not-found is decided by the typed existence precheck at the route
         (see [handle_gate_keeper_status_by_name]); an error out of the tool
         dispatch itself is a backend failure, not a 404. The substring
         classifier that used to pick the status here matched one of the two
         producer spellings of "keeper not found" by accident. *)
      let err = Tool_result.message result in
      `Bad_gateway, Channel_gate.error_json err
  | None ->
      `Service_unavailable, Channel_gate.error_json "keeper dispatch unavailable"

let sandbox_read_work_kind = Pool_work.Io

type gate_tool_worker_result =
  | Gate_tool_prepared of Server_cached_read_http.prepared_http
  | Gate_tool_error of Httpun.Status.t * string

let compute_gate_tool_result ~config ~kind ~sw ~clock ~tool_name ~read =
  Server_dashboard_http_runtime_support.run_dashboard_compute
    ~mode:Server_dashboard_http_runtime_support.Offloaded_readonly
    ~sw ~clock ~config ~kind ~name:__FUNCTION__
    (fun ~config ~sw ->
      let project, result = read ~config ~sw in
      let status, json = keeper_tool_response ~project ~tool_name result in
      match status with
      | `OK -> Gate_tool_prepared (Server_cached_read_http.prepare_json json)
      | other -> Gate_tool_error (other, Yojson.Safe.to_string json))

let respond_gate_tool_result request reqd = function
  | Gate_tool_prepared prepared ->
    Server_cached_read_http.respond_prepared
      ~extra_headers:(admitted_cors_headers request) ~request reqd prepared
  | Gate_tool_error (status, body) ->
    Http.Response.json ~status ~compress:false ~request
      ~extra_headers:(admitted_cors_headers request) body reqd

let respond_keeper_tool_json ?config ?(project = Fun.id) ?(kind = Pool_work.Cpu)
    ~sw ~clock state request reqd ~tool_name ~args =
  let config = match config with
    | Some config -> config
    | None -> Mcp_server.workspace_config state in
  (* Metadata, history, ledger projection and HTTP encoding belong off the
     HTTP scheduler; the sandbox read uses IO weight because it can wait for
     runtime processes. The response stays on the request's own domain without
     a second CPU-pool compression hop. *)
  let result =
    compute_gate_tool_result ~config ~kind ~sw ~clock ~tool_name
      ~read:(fun ~config ~sw ->
        project, Keeper_tool_surface.dispatch (gate_keeper_ctx ~config ~sw ~clock state)
          ~name:tool_name ~args)
  in
  respond_gate_tool_result request reqd result

type gate_path_stamp = {
  gp_dev : int;
  gp_ino : int;
  gp_size : int;
  gp_mtime : float;
  gp_ctime : float;
}

let equal_gate_path_stamp a b =
  a.gp_dev = b.gp_dev
  && a.gp_ino = b.gp_ino
  && a.gp_size = b.gp_size
  && Float.equal a.gp_mtime b.gp_mtime
  && Float.equal a.gp_ctime b.gp_ctime

let equal_opt_gate_stamp a b =
  match a, b with
  | None, None -> true
  | Some x, Some y -> equal_gate_path_stamp x y
  | Some _, None | None, Some _ -> false

let stat_gate_path_opt path =
  try
    let st = Unix.stat path in
    Some
      { gp_dev = st.st_dev
      ; gp_ino = st.st_ino
      ; gp_size = st.st_size
      ; gp_mtime = st.st_mtime
      ; gp_ctime = st.st_ctime
      }
  with Unix.Unix_error _ | Sys_error _ -> None

let gate_stamp_settled ~now = function
  | None -> true
  | Some st -> now -. st.gp_mtime >= 0.05 && now -. st.gp_ctime >= 0.05

let current_authz_snapshot () =
  match Runtime_account_access.current_multi_account_zone () with
  | Some (zone, _now_ms) ->
    (match Authz_zone.read zone with
     | Ok trusted ->
       let snap = (trusted :> Authz_zone.snapshot) in
       Some snap.Authz_zone.state, Some (Authz_record.next_seq snap.Authz_zone.head), true
     | Error (_ : Authz_zone.uncertain) -> None, None, false)
  | None ->
    (match Server_auth_context.current () with
     | Some { Server_auth_context.state; _ } -> Some state, None, false
     | None -> None, None, true)

let ownership_json_for_name (authz_state : Authz_state.t option) name =
  match
    Option.bind authz_state (fun state ->
      Authz_keeper_state.engine_owner state.Authz_state.keepers name)
  with
  | Some Authz_keeper_state.Operator ->
    `Assoc [ "kind", `String "operator" ]
  | Some (Authz_keeper_state.Person (owner, _)) ->
    `Assoc
      [ "kind", `String "person"
      ; "owner_account_id", `String (Authz_types.User_id.to_string owner)
      ]
  | None ->
    `Assoc [ "kind", `String "unknown" ]

let attach_ownership_to_row authz_state = function
  | `Assoc fields as row ->
    (match List.assoc_opt "name" fields with
     | Some (`String name) ->
       let ownership = ownership_json_for_name authz_state name in
       `Assoc (("ownership", ownership) :: List.remove_assoc "ownership" fields)
     | Some _ | None -> row)
  | other -> other

let attach_ownership_to_list authz_state = function
  | `List rows -> `List (List.map (attach_ownership_to_row authz_state) rows)
  | other -> other

let with_keeper_ownership authz_state = function
  | `Assoc fields ->
    `Assoc
      (List.map
         (fun (key, value) ->
            if String.equal key "keepers" || String.equal key "items" then
              key, attach_ownership_to_list authz_state value
            else
              key, value)
         fields)
  | other -> other

type gate_keepers_stamp = {
  gk_toml_dir : gate_path_stamp option;
  gk_meta_dir : gate_path_stamp option;
  gk_candle_ledger : gate_path_stamp option;
  gk_candle_config : gate_path_stamp option;
  gk_snapshot_gen : int;
  gk_registry_count : int;
  gk_authz_head : int option;
}

let equal_gate_keepers_stamp a b =
  equal_opt_gate_stamp a.gk_toml_dir b.gk_toml_dir
  && equal_opt_gate_stamp a.gk_meta_dir b.gk_meta_dir
  && equal_opt_gate_stamp a.gk_candle_ledger b.gk_candle_ledger
  && equal_opt_gate_stamp a.gk_candle_config b.gk_candle_config
  && a.gk_snapshot_gen = b.gk_snapshot_gen
  && a.gk_registry_count = b.gk_registry_count
  && Option.equal Int.equal a.gk_authz_head b.gk_authz_head

let gate_keepers_stamp_settled ~now s =
  gate_stamp_settled ~now s.gk_toml_dir
  && gate_stamp_settled ~now s.gk_meta_dir
  && gate_stamp_settled ~now s.gk_candle_ledger
  && gate_stamp_settled ~now s.gk_candle_config

let current_gate_keepers_stamp ~(config : Workspace.config) ~authz_head =
  let base_path = config.base_path in
  { gk_toml_dir =
      stat_gate_path_opt (Config_dir_resolver.keepers_dir_for_base_path ~base_path)
  ; gk_meta_dir = stat_gate_path_opt (Workspace.keepers_runtime_dir config)
  ; gk_candle_ledger = stat_gate_path_opt (Candle_ledger.path ~base_path)
  ; gk_candle_config =
      stat_gate_path_opt (Config_dir_resolver.candle_toml_path_for_base_path ~base_path)
  ; gk_snapshot_gen = Dashboard_projection_cache.snapshot_invalidation_generation ()
  ; gk_registry_count = List.length (Keeper_registry.all ~base_path ())
  ; gk_authz_head = authz_head
  }

type cached_gate_keepers_http = {
  cgk_stamp : gate_keepers_stamp;
  cgk_built_at : float;
  cgk_prepared : Server_cached_read_http.prepared_http;
}

let gate_keepers_http_cache_mu = Stdlib.Mutex.create ()
let gate_keepers_http_cache : (string * int * bool * bool, cached_gate_keepers_http) Hashtbl.t =
  Hashtbl.create 8
let gate_keepers_http_cache_max = 16
let gate_keepers_http_ttl_s = 2.0

(* Upper bound on rows in one keeper-list response, and the default. One
   constant so the two cannot drift: before masc#29077 the default was 100
   while the clamp was 200, so an unparameterised caller was capped below what
   the route was willing to serve, and neither number appeared in the answer.
   The response carries [total] and [truncated], so a workspace that outgrows
   this bound says so instead of returning a short list that looks complete. *)
let keeper_list_max_limit = 200

(** GET /api/v1/gate/keepers?limit=200&detailed=true&fresh=true&offset=<position>

    Authenticated keeper discovery for channel-side connectors. [limit] only
    narrows: it is clamped to [1, keeper_list_max_limit] and defaults to the
    bound. [name] narrows the roster to that Keeper's row, or to no row when
    it is not listed; that read never uses the list cache and is not cut by
    [limit]. A [name] that is not one Keeper name answers 400.
    Only a detailed roster without [name] accepts [offset]. Follow
    [next_offset] while [roster_revision] and the observer stay the same. *)
let handle_gate_keepers ~read_candle ~sw ~clock state request reqd =
  let scope = Mcp_server.workspace_scope state in
  let config = scope.config in
  let instance = Server_observer_scope.instance_id scope in
  let expected_fields =
    Uri.query (Uri.of_string request.Httpun.Request.target)
    |> List.concat_map (fun (key, values) ->
      let field = match key with
        | "expected_workspace" -> Some "base_path"
        | "expected_masc_root" -> Some "masc_root"
        | _ -> None in
      match field, values with
      | None, _ -> []
      | Some field, [] -> [field, `Null]
      | Some field, values -> List.map (fun value -> field, `String value) values)
  in
  let expected_workspace = match expected_fields with
    | [] -> `Assoc []
    | fields -> `Assoc ["expected_workspace", `Assoc fields] in
  match Workspace.validate_expected_workspace ~config expected_workspace with
  | Error Workspace.Invalid_workspace_precondition ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "invalid expected_workspace precondition; base_path and masc_root are required together")
  | Error Workspace.Workspace_precondition_failed ->
      respond_json_value_with_cors ~status:`Conflict request reqd
        (Channel_gate.error_json "Server workspace changed; refresh its identity before reading Keepers")
  | Ok _ ->
  let fresh =
    Uri.query (Uri.of_string request.Httpun.Request.target)
    |> List.filter (fun (key, _) -> String.equal key "fresh")
    |> function
       | [] | [ (_, [ "false" ]) ] -> Some false
       | [ (_, [ "true" ]) ] -> Some true
       | _ -> None
  in
  match fresh with
  | None ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "fresh must be one boolean value")
  | Some fresh ->
  let named =
    Uri.query (Uri.of_string request.Httpun.Request.target)
    |> List.filter (fun (key, _) -> String.equal key "name")
    |> function
       | [] -> Ok None
       | [ (_, [ raw ]) ] ->
           Result.map Option.some (Keeper_id.Keeper_name.of_string (String.trim raw))
       | _ -> Error "name must be one keeper name"
  in
  match named with
  | Error detail ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json detail)
  | Ok named ->
  let limit =
    int_query_param request "limit" ~default:keeper_list_max_limit
    |> fun value -> max 1 (min keeper_list_max_limit value)
  in
  let detailed = bool_query_param request "detailed" ~default:true in
  let offset =
    Keeper_roster_page.parse_offset ~detailed ~named:(Option.is_some named)
      (Uri.query (Uri.of_string request.Httpun.Request.target))
  in
  match offset with
  | Error detail ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json detail)
  | Ok offset ->
  let args =
    `Assoc
      ([ ("limit", `Int limit); ("detailed", `Bool detailed); ("fresh", `Bool fresh) ]
       @ match named with
         | None -> []
         | Some name -> [ ("name", `String (Keeper_id.Keeper_name.to_string name)) ])
  in
  let is_admin =
    match Server_auth_context.current () with
    | Some { Server_auth_context.caller; _ } -> Server_auth_context.is_admin_session caller
    | None -> false
  in
  let authz_state, authz_head, authz_cacheable = current_authz_snapshot () in
  let read ~(config : Workspace.config) ~sw:_ =
    (* One worker owns this observation. Failures, portraits, accounts and
       the decay basis must all describe the same ledger read. *)
    let candle = if is_admin then Some (lazy (read_candle ~base_path:config.base_path)) else None in
    let project roster =
      let roster = match candle with
        | None -> roster
        | Some observed -> Dashboard_projection_cache.with_current_gate_keeper_observations
            ~config ~candle:(Lazy.force observed) roster in
      let roster = with_keeper_ownership authz_state roster in
      match roster with
      | `Assoc fields ->
          let fields = Keeper_roster_page.bind_projection ~instance ~admin:is_admin ~authz_head fields in
          `Assoc (("observer_instance_id", `String instance) :: fields)
      | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as other -> other
    in
    project, Some (Keeper_tool_surface.observer_list ?candle ?offset ~instance ~config args)
  in
  let compute () =
    compute_gate_tool_result ~config ~kind:Pool_work.Cpu ~sw ~clock ~tool_name:"masc_keeper_list" ~read
  in
  if fresh || Option.is_some named || Option.is_some offset then
    respond_gate_tool_result request reqd (compute ())
  else
    let key = instance, limit, detailed, is_admin in
    let now = Time_compat.now () in
    let stamp_before = current_gate_keepers_stamp ~config ~authz_head in
    let hit =
      if authz_cacheable && gate_keepers_stamp_settled ~now stamp_before then
        Stdlib.Mutex.protect gate_keepers_http_cache_mu (fun () ->
          match Hashtbl.find_opt gate_keepers_http_cache key with
          | Some cached
            when equal_gate_keepers_stamp cached.cgk_stamp stamp_before
                 && now -. cached.cgk_built_at >= 0.0
                 && now -. cached.cgk_built_at < gate_keepers_http_ttl_s ->
            Some cached.cgk_prepared
          | Some _ | None -> None)
      else None
    in
    match hit with
    | Some prepared ->
      Server_cached_read_http.respond_prepared
        ~extra_headers:(admitted_cors_headers request) ~request reqd prepared
    | None ->
      let result = compute () in
      (match result with
       | Gate_tool_prepared prepared ->
         let now_after = Time_compat.now () in
         let _state_after, authz_head_after, authz_cacheable_after = current_authz_snapshot () in
         let stamp_after = current_gate_keepers_stamp ~config ~authz_head:authz_head_after in
         if authz_cacheable
            && authz_cacheable_after
            && gate_keepers_stamp_settled ~now stamp_before
            && equal_gate_keepers_stamp stamp_before stamp_after
            && gate_keepers_stamp_settled ~now:now_after stamp_after
         then
           Stdlib.Mutex.protect gate_keepers_http_cache_mu (fun () ->
             if Hashtbl.length gate_keepers_http_cache >= gate_keepers_http_cache_max
                && not (Hashtbl.mem gate_keepers_http_cache key)
             then Hashtbl.clear gate_keepers_http_cache;
             Hashtbl.replace gate_keepers_http_cache key
               { cgk_stamp = stamp_after
               ; cgk_built_at = now_after
               ; cgk_prepared = prepared
               })
       | Gate_tool_error _ -> ());
      respond_gate_tool_result request reqd result

(** GET /api/v1/gate/keeper-status?name=<keeper>

    Authenticated single-keeper status for connector control routes. *)
let handle_gate_keeper_status_by_name ?config ?(sandbox_observation = false) ~sw ~clock state request reqd =
  let config = match config with Some config -> config | None -> Mcp_server.workspace_config state in
  match query_param request "name" with
  | Some raw_name ->
      let name = String.trim raw_name in
      if name = "" then
        respond_json_value_with_cors ~status:`Bad_request request reqd
          (Channel_gate.error_json "name is required")
      else (
        (* Typed 404: existence is answered by the meta layer before the
           status dispatch runs, so the proxy below never has to guess
           not-found back out of a rendered error. *)
        match keeper_exists ~config name with
        | Error err ->
            respond_json_value_with_cors ~status:`Service_unavailable request
              reqd
              (Channel_gate.error_json err)
        | Ok false ->
            respond_json_value_with_cors ~status:`Not_found request reqd
              (Channel_gate.error_json ("unknown keeper: " ^ name))
        | Ok true ->
            let args = `Assoc
              ([ ("name", `String name) ]
               @ if sandbox_observation then
                   [ ("fast", `Bool true)
                   ; ("include_repository_checkouts", `Bool false) ]
                 else []) in
            let kind = if sandbox_observation then sandbox_read_work_kind else Pool_work.Cpu in
            respond_keeper_tool_json ~config ~kind ~sw ~clock state request reqd
              ~tool_name:"masc_keeper_status" ~args)
  | None ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "name is required")

let handle_gate_keeper_kata_name ~config ~sw ~clock _state request reqd =
  match query_param request "name" with
  | None | Some "" ->
    respond_json_value_with_cors ~status:`Bad_request request reqd
      (Channel_gate.error_json "name is required")
  | Some raw_name ->
    let name = String.trim raw_name in
    if name = "" then
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "name is required")
    else
      match keeper_exists ~config name with
      | Error err ->
        respond_json_value_with_cors ~status:`Service_unavailable request reqd
          (Channel_gate.error_json err)
      | Ok false ->
        respond_json_value_with_cors ~status:`Not_found request reqd
          (Channel_gate.error_json ("unknown keeper: " ^ name))
      | Ok true ->
        let status, body =
          Server_dashboard_http_runtime_support.run_dashboard_compute
            ~mode:Server_dashboard_http_runtime_support.Offloaded_readonly
            ~sw ~clock ~config ~kind:sandbox_read_work_kind ~name:__FUNCTION__
            (fun ~config ~sw:_ ->
               match Keeper_status_detail.kata_name_observation_config ~config ~keeper_name:name
                       ~timeout_sec:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io ()) with
               | Ok json -> `OK, Yojson.Safe.to_string json
               | Error detail -> `Bad_gateway, Yojson.Safe.to_string (Channel_gate.error_json detail)) in
        respond_json_with_cors ~status request reqd body

let capture_required_workspace state request =
  (* Capture once: workspace_scope is atomic and can switch while a read is
     in flight. Admission and the handler must name the same config. *)
  let config = Mcp_server.workspace_config state in
  match Server_auth.validate_read_workspace_precondition
      ~config request with
  | Ok Server_auth.Workspace_read_unbound -> Error Workspace.Invalid_workspace_precondition
  | Ok Server_auth.Workspace_read_matched -> Ok config
  | Error error -> Error error
;;

module Sandbox_read_for_testing = struct
  let work_kind = sandbox_read_work_kind
  let capture_workspace = capture_required_workspace
  let http_status_code_of_outbound out =
    Httpun.Status.to_code (http_status_of_outbound out)
  let http_status_code_of_gate_error err =
    Httpun.Status.to_code (http_status_of_gate_error err)
end

let with_required_workspace_read state handler request reqd =
  match capture_required_workspace state request with
  | Ok config ->
    Http_server_eio.Response.with_scoped_headers [Workspace.read_precondition_admission_header]
      (fun () -> handler ~config state request reqd)
  | Error error ->
    let body, status = Server_auth.read_workspace_precondition_error_response error in
    respond_json_value_with_cors ~status request reqd body
;;

(** GET /api/v1/gate/keeper-sandbox-logs?name=<keeper>&tail=<n>

    Authenticated host-runtime log read for the selected Keeper. Discovery is
    label-scoped by the sandbox layer; the route never accepts a caller-owned
    container id.

    A profile that keeps no container on this host is a normal answer, not a
    gateway fault: it returns 200 with state="no_local_stream". A 502 means
    that the local log execution context or runtime could not be read. *)
let handle_gate_keeper_sandbox_logs state request reqd =
  let respond ?(status = `OK) value =
    (* Container stdout/stderr can contain credentials. It is deliberately
       not exposed to browser origins, even after token authentication. *)
    Http_server_eio.Response.json_value ~status ~request value reqd
  in
  let keeper_name =
    query_param request "name"
    |> Option.map String.trim
    |> Option.value ~default:""
  in
  if String.equal keeper_name "" then
    respond ~status:`Bad_request (Channel_gate.error_json "name is required")
  else
    Server_auth_gate_wrappers.with_keeper_access
      reqd
      ~scope:Server_auth_context.Sandbox_or_stop
      ~keeper:keeper_name
      (fun () ->
    let config = Mcp_server.workspace_config state in
    let tail = int_query_param request "tail" ~default:200 |> max 1 |> min 500 in
    let timeout_sec =
      Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io ()
    in
    (match
       Keeper_sandbox_control.logs_json ~config ~keeper_name ~timeout_sec ~tail ()
     with
     | Ok json -> respond json
     | Error (Keeper_sandbox_control.Sandbox_logs_meta_read_failed detail) ->
       respond ~status:`Service_unavailable (Channel_gate.error_json detail)
     | Error Keeper_sandbox_control.Sandbox_logs_keeper_not_found ->
       respond ~status:`Not_found
         (Channel_gate.error_json ("unknown keeper: " ^ keeper_name))
     | Error (Keeper_sandbox_control.Sandbox_logs_backend_failed detail) ->
       respond ~status:`Bad_gateway (Channel_gate.error_json detail)))

(** GET /api/v1/gate/keeper-shims

    Every keeper's execution lane as this process last saw it: the shim's
    release and protocol, when that was read, and the last dispatch. The
    operator's view of what [keeper_lane_status] gives one keeper about itself.
    Read-only; it starts no guest and asks no endpoint, so a lane nobody has
    used since the server started reads as not asked. *)
let handle_gate_keeper_shims state request reqd =
  let config = Mcp_server.workspace_config state in
  match Keeper_shim_fleet.json ~config with
  | Ok json -> Http_server_eio.Response.json_value ~request json reqd
  | Error error ->
    Http_server_eio.Response.json_value ~status:`Service_unavailable ~request
      (Channel_gate.error_json (Keeper_shim_fleet.error_detail error))
      reqd

(** Bind one target: the shared channel row, Discord's channel or server row
    with its stance, or Slack's row for a workspace's direct messages. *)
let bind_with_connector (module C : Channel_gate_connector.S)
    (request : Gate_connector_binding_request.bind) ~actor_name =
  let keeper_name = request.keeper_name in
  match request.target with
  | Gate_connector_binding_request.Shared_channel channel_id ->
      C.bind ~channel_id ~keeper_name ~actor_name
  | Gate_connector_binding_request.Discord_row { target; stance } ->
      Channel_gate_discord_state.bind_target ~target ~keeper_name ~stance
        ~actor_name
  | Gate_connector_binding_request.Slack_direct_messages { team_id } ->
      Channel_gate_slack_state.bind_direct_messages ~team_id ~keeper_name
        ~actor_name

let unbind_with_connector (module C : Channel_gate_connector.S)
    (request : Gate_connector_binding_request.unbind) ~actor_name =
  match request.subject, request.expected_keeper_name with
  | Gate_connector_binding_request.Shared_channel_id channel_id, None ->
      C.unbind ~channel_id ~actor_name
  | Gate_connector_binding_request.Shared_channel_id channel_id,
    Some expected_keeper_name ->
      C.unbind_if_keeper ~channel_id ~expected_keeper_name ~actor_name
  | Gate_connector_binding_request.Discord_target target, expected_keeper_name ->
      Channel_gate_discord_state.unbind_target ?expected_keeper_name ~target
        ~actor_name ()
  | Gate_connector_binding_request.Slack_direct_messages_team team_id,
    expected_keeper_name ->
      Channel_gate_slack_state.unbind_direct_messages ?expected_keeper_name
        ~team_id ~actor_name ()

(* Serializes concurrent Slack shared-binding mutations
   ([POST /api/v1/gate/connector/{bind,unbind}?name=slack]) and dedicated app
   CRUD ([POST/DELETE /api/v1/gate/connector/slack/apps]) so route-status
   checks, duplicate-token checks, shared-binding writes/unbinds, atomic TOML
   writes/deletes, and live fiber reloads never interleave. Every exception is
   captured inside the critical section and re-raised outside so the mutex can
   never be poisoned. *)
let with_non_poisoning_lock mu f =
  match
    Eio.Mutex.use_rw ~protect:false mu (fun () ->
      try `Ok (f ()) with
      | Eio.Cancel.Cancelled _ as exn ->
        `Cancelled (exn, Printexc.get_raw_backtrace ())
      | exn ->
        `Raised (exn, Printexc.get_raw_backtrace ()))
  with
  | `Ok result -> result
  | `Cancelled (exn, bt) -> Printexc.raise_with_backtrace exn bt
  | `Raised (exn, bt) -> Printexc.raise_with_backtrace exn bt

let slack_apps_crud_mu = Eio.Mutex.create ()
let discord_config_crud_mu = Eio.Mutex.create ()
let telegram_config_crud_mu = Eio.Mutex.create ()
let imessage_config_crud_mu = Eio.Mutex.create ()

let with_slack_apps_crud_lock f = with_non_poisoning_lock slack_apps_crud_mu f
let with_discord_config_crud_lock f = with_non_poisoning_lock discord_config_crud_mu f
let with_telegram_config_crud_lock f = with_non_poisoning_lock telegram_config_crud_mu f
let with_imessage_config_crud_lock f = with_non_poisoning_lock imessage_config_crud_mu f

(** Shared bind handler: parse body, validate keeper, dispatch to connector. *)
let handle_bind_for_connector ~sw ~clock state request reqd ~connector_name
    ~(connector : (module Channel_gate_connector.S)) =
  Http.Request.read_body_async reqd (fun body_str ->
    match Yojson.Safe.from_string body_str with
    | exception Yojson.Json_error _ ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "invalid json")
    | json ->
      (match
         Gate_connector_binding_request.parse_bind ~connector_id:connector_name json
       with
       | Error message ->
         respond_json_value_with_cors ~status:`Bad_request request reqd
           (Channel_gate.error_json message)
       | Ok bind_request ->
         let keeper_name = bind_request.keeper_name in
         (match keeper_exists ~config:(Mcp_server.workspace_config state) keeper_name with
          | Error err ->
              respond_json_value_with_cors ~status:`Service_unavailable request reqd
                (Channel_gate.error_json err)
          | Ok false ->
              respond_json_value_with_cors ~status:`Not_found request reqd
                (Channel_gate.error_json ("unknown keeper: " ^ keeper_name))
          | Ok true -> (
              let actor_name =
                sanitized_dashboard_actor_for_request request
                |> Option.value ~default:"dashboard"
                |> String.trim
              in
              if String.equal connector_name Channel_gate_slack_state.connector_id then (
                let status, response_json =
                  with_slack_apps_crud_lock (fun () ->
                    match Slack_apps.keeper_route_status ~keeper_name with
                    | Slack_apps.Discovery_pending ->
                      ( `Service_unavailable
                      , Channel_gate.error_json
                          "Slack app discovery has not finished yet; retry after startup completes" )
                    | Slack_apps.Route Slack_app.Own_app ->
                      ( `Conflict
                      , Channel_gate.error_json
                          (Printf.sprintf
                             "keeper %s uses its own Slack app; remove its dedicated Slack app \
                              before binding shared-app rows"
                             keeper_name) )
                    | Slack_apps.Route Slack_app.Shared_rows ->
                      (match bind_with_connector connector bind_request ~actor_name with
                       | Ok _payload ->
                         Server_slack_in_process_gateway.reconcile_rows_remain_keeper_apps ~state;
                         (`OK, Channel_gate_slack_state.status_json ())
                       | Error err -> (`Internal_server_error, Channel_gate.error_json err)))
                in
                respond_json_value_with_cors ~status request reqd response_json)
              else
                match bind_with_connector connector bind_request ~actor_name with
                | Ok payload ->
                    if
                      String.equal connector_name
                        Channel_gate_discord_state.connector_id
                    then
                      Server_discord_in_process_gateway.request_directory_refresh
                        ~sw ~clock
                        ~base_dir:(Mcp_server.workspace_config state).base_path;
                    respond_json_value_with_cors ~status:`OK request reqd payload
                | Error err ->
                    respond_json_value_with_cors ~status:`Internal_server_error
                      request reqd (Channel_gate.error_json err)))))

(** Shared unbind handler: parse body, dispatch to connector. *)
let handle_unbind_for_connector state request reqd ~connector_name
    ~(connector : (module Channel_gate_connector.S)) =
  Http.Request.read_body_async reqd (fun body_str ->
    match Yojson.Safe.from_string body_str with
    | exception Yojson.Json_error _ ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "invalid json")
    | json ->
      (match
         Gate_connector_binding_request.parse_unbind ~connector_id:connector_name json
       with
       | Error message ->
         respond_json_value_with_cors ~status:`Bad_request request reqd
           (Channel_gate.error_json message)
       | Ok unbind_request ->
         let actor_name =
           sanitized_dashboard_actor_for_request request
           |> Option.value ~default:"dashboard"
           |> String.trim
         in
         let run_unbind () =
           match unbind_with_connector connector unbind_request ~actor_name with
           | Ok payload ->
             if String.equal connector_name Channel_gate_slack_state.connector_id then (
               Server_slack_in_process_gateway.reconcile_rows_remain_keeper_apps ~state;
               (`OK, Channel_gate_slack_state.status_json ()))
             else (`OK, payload)
           | Error "binding not found" ->
             (`Not_found, Channel_gate.error_json "binding not found")
           | Error "binding changed" ->
             (`Conflict, Channel_gate.error_json "binding changed")
           | Error err ->
             (`Internal_server_error, Channel_gate.error_json err)
         in
         let status, response_json =
           if String.equal connector_name Channel_gate_slack_state.connector_id then
             with_slack_apps_crud_lock run_unbind
           else run_unbind ()
         in
         respond_json_value_with_cors ~status request reqd response_json))

(** POST /api/v1/gate/connector/bind?name=<connector>

    Generic connector bind.  Dispatches to the registered connector's
    [bind] function.  Validates keeper existence before binding. *)
let handle_gate_connector_bind ~sw ~clock state request reqd =
  let connector_name =
    query_param request "name"
    |> Option.map String.trim
    |> Option.value ~default:""
  in
  if connector_name = "" then
    respond_json_value_with_cors ~status:`Bad_request request reqd
      (Channel_gate.error_json "name is required")
  else
    match Channel_gate_connector.find connector_name with
    | None ->
        respond_json_value_with_cors ~status:`Not_found request reqd
          (Channel_gate.error_json ("unknown connector: " ^ connector_name))
    | Some connector ->
        handle_bind_for_connector ~sw ~clock state request reqd
          ~connector_name ~connector

(** POST /api/v1/gate/connector/unbind?name=<connector>

    Generic connector unbind. *)
let handle_gate_connector_unbind state request reqd =
  let connector_name =
    query_param request "name"
    |> Option.map String.trim
    |> Option.value ~default:""
  in
  if connector_name = "" then
    respond_json_value_with_cors ~status:`Bad_request request reqd
      (Channel_gate.error_json "name is required")
  else
    match Channel_gate_connector.find connector_name with
    | None ->
        respond_json_value_with_cors ~status:`Not_found request reqd
          (Channel_gate.error_json ("unknown connector: " ^ connector_name))
    | Some connector ->
        handle_unbind_for_connector state request reqd ~connector_name
          ~connector

type slack_app_upsert_request = {
  keeper_name : string;
  app_token : string;
  bot_token : string;
  unbind_shared : bool;
}

let validate_json_object_keys ~allowed fields =
  let seen = Hashtbl.create (List.length fields) in
  let rec check = function
    | [] -> Ok ()
    | (key, _) :: rest ->
      if not (List.mem key allowed) then Error ("unknown field: " ^ key)
      else if Hashtbl.mem seen key then Error ("duplicate field: " ^ key)
      else (
        Hashtbl.add seen key ();
        check rest)
  in
  check fields

let is_valid_slack_token_chars value =
  String.for_all (fun c -> c > ' ' && c <= '~') value

let parse_slack_token ~field_name ~prefix fields =
  match List.assoc_opt field_name fields with
  | None -> Error (field_name ^ " is required")
  | Some (`String raw) ->
    let trimmed = String.trim raw in
    if
      String.length trimmed > String.length prefix
      && String.starts_with ~prefix trimmed
      && is_valid_slack_token_chars trimmed
    then Ok trimmed
    else
      Error
        (Printf.sprintf "%s must start with %s and contain no whitespace"
           field_name prefix)
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
    Error (field_name ^ " must be a string")

let parse_required_keeper_name fields =
  match List.assoc_opt "keeper_name" fields with
  | None -> Error "keeper_name is required"
  | Some (`String raw) ->
    let trimmed = String.trim raw in
    if String.equal trimmed "" then Error "keeper_name is required"
    else Ok trimmed
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
    Error "keeper_name must be a string"

let parse_optional_bool ~field_name fields =
  match List.assoc_opt field_name fields with
  | None -> Ok false
  | Some (`Bool value) -> Ok value
  | Some (`Null | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) ->
    Error (field_name ^ " must be a boolean")

let parse_slack_app_upsert_json json =
  let open Result.Syntax in
  match json with
  | `Assoc fields ->
    let* () =
      validate_json_object_keys
        ~allowed:[ "keeper_name"; "app_token"; "bot_token"; "unbind_shared" ]
        fields
    in
    let* keeper_name = parse_required_keeper_name fields in
    let* app_token = parse_slack_token ~field_name:"app_token" ~prefix:"xapp-" fields in
    let* bot_token = parse_slack_token ~field_name:"bot_token" ~prefix:"xoxb-" fields in
    let* unbind_shared = parse_optional_bool ~field_name:"unbind_shared" fields in
    Ok { keeper_name; app_token; bot_token; unbind_shared }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "request body must be a JSON object"

let parse_slack_app_delete_request ~query_keeper ~body_str =
  let query_keeper =
    match Option.map String.trim query_keeper with
    | Some value when not (String.equal value "") -> Some value
    | Some _ | None -> None
  in
  let trimmed_body = String.trim body_str in
  if String.equal trimmed_body "" then
    match query_keeper with
    | Some keeper_name -> Ok keeper_name
    | None -> Error "keeper_name is required"
  else
    match Yojson.Safe.from_string trimmed_body with
    | exception Yojson.Json_error _ -> Error "invalid json"
    | `Assoc fields ->
      let open Result.Syntax in
      let* () = validate_json_object_keys ~allowed:[ "keeper_name" ] fields in
      let* body_keeper = parse_required_keeper_name fields in
      (match query_keeper with
       | Some q when not (String.equal q body_keeper) ->
         Error "conflicting keeper_name in query and request body"
       | Some _ | None -> Ok body_keeper)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "request body must be a JSON object"

let duplicate_token_error_message = function
  | Slack_app.Shared -> "token duplicates the shared Slack app configuration"
  | Slack_app.Keeper_app { keeper_name } ->
    Printf.sprintf "token duplicates the Slack app of keeper %s" keeper_name

let remaining_bindings_conflict_json
    ({ Server_slack_keeper_apps.channels; direct_messages } : Server_slack_keeper_apps.rows) =
  let reason =
    Slack_app.not_started_to_string (Slack_app.Rows_remain { channels; direct_messages })
  in
  `Assoc
    [ "ok", `Bool false
    ; "error", `String reason
    ; "remaining_channels", `List (List.map (fun id -> `String id) channels)
    ; "remaining_direct_messages", `List (List.map (fun id -> `String id) direct_messages)
    ]

(* A token Slack did not accept stops the save before anything is changed.
   A refusal is the caller's input; no answer is Slack's or the network's
   condition, and the same request may pass later. *)
let slack_token_check_response (failure : Server_slack_app_token_check.failure) =
  let status =
    match failure with
    | Server_slack_app_token_check.Refused _ -> `Bad_request
    | Server_slack_app_token_check.No_answer _ -> `Service_unavailable
  in
  ( status
  , `Assoc
      [ "ok", `Bool false
      ; "error", `String (Server_slack_app_token_check.failure_message failure)
      ; "token_check", Server_slack_app_token_check.failure_json failure
      ] )

let unbind_shared_rows_for_keeper ~keeper_name ~actor_name
    ({ Server_slack_keeper_apps.channels; direct_messages } : Server_slack_keeper_apps.rows) =
  let rec unbind_channels = function
    | [] -> Ok ()
    | channel_id :: rest ->
      (match
         Channel_gate_slack_state.unbind_if_keeper
           ~channel_id ~expected_keeper_name:keeper_name ~actor_name
       with
       | Ok _ | Error ("binding not found" | "binding changed") -> unbind_channels rest
       | Error err -> Error err)
  in
  let rec unbind_dms = function
    | [] -> Ok ()
    | team_id :: rest ->
      (match
         Channel_gate_slack_state.unbind_direct_messages
           ~expected_keeper_name:keeper_name ~team_id ~actor_name ()
       with
       | Ok _ | Error ("binding not found" | "binding changed") -> unbind_dms rest
       | Error err -> Error err)
  in
  let open Result.Syntax in
  let* () = unbind_channels channels in
  unbind_dms direct_messages

(** POST /api/v1/gate/connector/slack/apps

    Admin-session-only upsert/rotation for a Keeper's dedicated Slack app.
    Asks Slack about both tokens first ([slack]); only when Slack accepts
    them does it remove the Keeper's shared rows, write
    [<base>/.masc/connectors/slack/apps/<keeper>.toml] with [0o600] atomically
    and live hot-reload its Socket Mode gateway fiber without restarting the
    server. Never echoes tokens in responses or errors. *)
let handle_gate_connector_slack_app_upsert
    ~(slack : Server_slack_app_token_check.slack) state request reqd =
  Http.Request.read_body_async reqd (fun body_str ->
    match Yojson.Safe.from_string body_str with
    | exception Yojson.Json_error _ ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "invalid json")
    | json ->
      (match parse_slack_app_upsert_json json with
       | Error message ->
         respond_json_value_with_cors ~status:`Bad_request request reqd
           (Channel_gate.error_json message)
       | Ok { keeper_name; app_token; bot_token; unbind_shared } ->
         let actor_name =
           sanitized_dashboard_actor_for_request request
           |> Option.value ~default:"dashboard"
           |> String.trim
         in
         let status, response_json =
           with_slack_apps_crud_lock (fun () ->
             if Slack_apps.discovery_pending () then
               ( `Service_unavailable
               , Channel_gate.error_json
                   "Slack app discovery has not finished yet; retry after startup completes" )
             else
               match (Slack_apps.find Slack_app.Shared).Slack_apps.startup_error with
               | Some err -> (`Service_unavailable, Channel_gate.error_json err)
               | None ->
                 (match Env_config_slack.unavailable_reason () with
                  | Some reason -> (`Service_unavailable, Channel_gate.error_json reason)
                 | None ->
                   let config = Mcp_server.workspace_config state in
                   (match keeper_exists ~config keeper_name with
                    | Error err -> (`Service_unavailable, Channel_gate.error_json err)
                    | Ok false ->
                      (`Not_found, Channel_gate.error_json ("unknown keeper: " ^ keeper_name))
                    | Ok true ->
                      let shared =
                        { Server_slack_keeper_apps.shared_app_token =
                            Env_config_slack.app_token_opt ()
                        ; shared_bot_token = Env_config_slack.bot_token_opt ()
                        }
                      in
                      (match
                         Server_slack_keeper_apps.find_duplicate_token
                           ~base_path:config.base_path ~shared ~except_keeper:keeper_name
                           { Server_slack_keeper_apps.app_token; bot_token }
                       with
                       | Error detail ->
                         (`Service_unavailable, Channel_gate.error_json detail)
                       | Ok (Some owner) ->
                         (`Conflict, Channel_gate.error_json (duplicate_token_error_message owner))
                       | Ok None ->
                         let write_and_reload () =
                           match
                             Server_slack_keeper_apps.write_app_file
                               ~base_path:config.base_path ~keeper_name ~app_token ~bot_token
                           with
                           | Error (Server_slack_keeper_apps.Write_before_rename detail) ->
                             (`Internal_server_error, Channel_gate.error_json detail)
                           | Error (Server_slack_keeper_apps.Write_after_rename detail) ->
                             (* File was already atomically published on disk;
                                converge live in-memory and gateway state
                                before surfacing the parent-sync failure. *)
                             ignore
                               (Server_slack_in_process_gateway.reload_keeper_app
                                  ~state ~keeper_name ~app_token ~bot_token
                                : (unit, string) result);
                             (`Internal_server_error, Channel_gate.error_json detail)
                           | Ok () ->
                             (match
                                Server_slack_in_process_gateway.reload_keeper_app
                                  ~state ~keeper_name ~app_token ~bot_token
                              with
                              | Ok () -> (`OK, Channel_gate_slack_state.status_json ())
                              | Error detail ->
                                (`Service_unavailable, Channel_gate.error_json detail))
                         in
                         (* Local refusals come first; Slack is asked only for a
                            save that would otherwise go through, and before the
                            first row is removed. The lock stays held meanwhile,
                            so no other Slack settings change can slip between
                            the answer and the write; each call ends at its
                            request timeout. *)
                         let once_slack_accepts_tokens continue =
                           match
                             Server_slack_app_token_check.check slack ~app_token ~bot_token
                           with
                           | Ok () -> continue ()
                           | Error failure -> slack_token_check_response failure
                         in
                         (match Server_slack_keeper_apps.binding_rows_for ~keeper_name with
                          | Error err ->
                            ( `Service_unavailable
                            , Channel_gate.error_json
                                ("shared Slack binding rows unreadable: "
                                 ^ Channel_gate_binding_store.binding_store_error_to_string err) )
                          | Ok { Server_slack_keeper_apps.channels = []; direct_messages = [] } ->
                            once_slack_accepts_tokens write_and_reload
                          | Ok remaining ->
                            if not unbind_shared then
                              (`Conflict, remaining_bindings_conflict_json remaining)
                            else
                              once_slack_accepts_tokens @@ fun () ->
                              (match
                                 unbind_shared_rows_for_keeper ~keeper_name ~actor_name remaining
                               with
                               | Error err ->
                                 (`Internal_server_error, Channel_gate.error_json err)
                               | Ok () ->
                                 (match Server_slack_keeper_apps.binding_rows_for ~keeper_name with
                                  | Error err ->
                                    ( `Service_unavailable
                                    , Channel_gate.error_json
                                        ("shared Slack binding rows unreadable: "
                                         ^ Channel_gate_binding_store.binding_store_error_to_string err) )
                                  | Ok { Server_slack_keeper_apps.channels = []; direct_messages = [] } ->
                                    write_and_reload ()
                                  | Ok still_remaining ->
                                    (`Conflict, remaining_bindings_conflict_json still_remaining))))))))
         in
         respond_json_value_with_cors ~status request reqd response_json))

(** DELETE /api/v1/gate/connector/slack/apps

    Admin-session-only removal for a Keeper's dedicated Slack app. Deletes its
    TOML file, stops its running Socket Mode fiber, and removes its
    {!Slack_apps} entry so the Keeper returns to shared-app routing without
    restarting the server. *)
let handle_gate_connector_slack_app_delete state request reqd =
  Http.Request.read_body_async reqd (fun body_str ->
    match
      parse_slack_app_delete_request
        ~query_keeper:(query_param request "keeper")
        ~body_str
    with
    | Error message ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json message)
    | Ok keeper_name ->
      let status, response_json =
        with_slack_apps_crud_lock (fun () ->
          if Slack_apps.discovery_pending () then
            ( `Service_unavailable
            , Channel_gate.error_json
                "Slack app discovery has not finished yet; retry after startup completes" )
          else
            let config = Mcp_server.workspace_config state in
            match keeper_exists ~config keeper_name with
            | Error err -> (`Service_unavailable, Channel_gate.error_json err)
            | Ok false ->
              (`Not_found, Channel_gate.error_json ("unknown keeper: " ^ keeper_name))
            | Ok true ->
              (match
                 Server_slack_keeper_apps.delete_app_file
                   ~base_path:config.base_path ~keeper_name
               with
               | Error detail ->
                 (`Internal_server_error, Channel_gate.error_json detail)
               | Ok (_ : bool) ->
                 Server_slack_in_process_gateway.stop_keeper_app ~keeper_name;
                 (`OK, Channel_gate_slack_state.status_json ())))
      in
      respond_json_value_with_cors ~status request reqd response_json)

let read_optional_runtime_toml ~runtime_path =
  match Unix.lstat runtime_path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ""
  | exception Unix.Unix_error (code, _, _) -> Error (Unix.error_message code)
  | _ -> Safe_ops.read_file_safe runtime_path

let parse_enabled_json json =
  let open Result.Syntax in
  match json with
  | `Assoc fields ->
    let* () = validate_json_object_keys ~allowed:[ "enabled" ] fields in
    (match List.assoc_opt "enabled" fields with
     | Some (`Bool value) -> Ok value
     | None -> Error "enabled is required"
     | Some (`Null | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) ->
       Error "enabled must be a boolean")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "request body must be a JSON object"

let commit_connector_enabled_config ~namespace ~runtime_path ~enabled =
  match Fs_compat.mkdir_p (Filename.dirname runtime_path) with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    Error
      ( `Service_unavailable
      , Channel_gate.error_json
          ("config directory preparation failed: " ^ Printexc.to_string exn) )
  | () ->
    (match
       Runtime.with_config_lock ~runtime_config_path:runtime_path (fun () ->
         let inner =
           match read_optional_runtime_toml ~runtime_path with
           | Error detail ->
             Error
               ( `Service_unavailable
               , Channel_gate.error_json ("runtime.toml read failed: " ^ detail) )
           | Ok current_text ->
             (match
                Toml_line_editor.edit_nested_scalar current_text
                  ~path:[ Runtime_toml_namespace.key namespace ]
                  ~key:"enabled"
                  ~value:(Some (Toml_line_editor.Bool enabled))
              with
              | Error err ->
                Error
                  ( `Bad_request
                  , Channel_gate.error_json
                      ("runtime.toml edit refused: "
                       ^ Toml_line_editor.nested_edit_error_message err) )
              | Ok updated_text ->
                let open Result.Syntax in
                let* () =
                  if enabled && namespace = Runtime_toml_namespace.Imessage then
                    Result.bind (Otoml.Parser.from_string_result updated_text)
                      Server_connector_credentials.parse_imessage_runtime_config
                    |> Result.map ignore
                    |> Result.map_error (fun detail ->
                      (`Bad_request, Channel_gate.error_json detail))
                  else Ok ()
                in
                (match
                   Runtime.commit_config_text_locked
                     ~runtime_config_path:runtime_path updated_text
                 with
                 | Ok receipt ->
                   Workspace_dataset_event.announce
                     Workspace_dataset_event.Runtime_config;
                   Ok receipt.Runtime.order
                 | Error (Runtime.Config_commit_refused detail) ->
                   Error
                     ( `Bad_request
                     , Channel_gate.error_json ("runtime.toml rejected: " ^ detail) )
                 | Error (Runtime.Config_commit_write_failed failure) ->
                   Error
                     ( `Service_unavailable
                     , Channel_gate.error_json
                         ("runtime.toml commit failed: "
                          ^ Fs_compat.atomic_replace_failure_to_string failure) )))
         in
         Ok inner)
     with
     | Ok inner -> inner
     | Error detail ->
       Error
         ( `Service_unavailable
         , Channel_gate.error_json ("runtime config lock failed: " ^ detail) ))

let handle_gate_connector_enabled ~label ~namespace ~with_lock ~set_enabled state request reqd =
  Http.Request.read_body_async reqd (fun body_str ->
    match Yojson.Safe.from_string body_str with
    | exception Yojson.Json_error _ ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "invalid json")
    | json ->
      (match parse_enabled_json json with
       | Error message ->
         respond_json_value_with_cors ~status:`Bad_request request reqd
           (Channel_gate.error_json message)
       | Ok enabled ->
         let status, response_json =
           with_lock (fun () ->
             let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
             let runtime_path =
               Config_dir_resolver.runtime_toml_path_for_base_path ~base_path
             in
             match commit_connector_enabled_config ~namespace ~runtime_path ~enabled with
             | Error err -> err
             | Ok commit_order ->
               (* Runs outside [Runtime.with_config_lock] to preserve lock
                  ordering while still serialized under [with_lock] and fenced
                  by [commit_order]. *)
               (match set_enabled ~commit_order ~enabled () with
                | Ok () ->
                  ( `OK
                  , `Assoc
                      [ "ok", `Bool true
                      ; "enabled", `Bool enabled
                      ; "reload_scope", `String "hot_reload"
                      ] )
                | Error detail ->
                  ( `Service_unavailable
                  , Channel_gate.error_json
                      (Printf.sprintf
                         "runtime.toml updated, but live %s connector toggle failed: %s"
                         label detail) )))
         in
         respond_json_value_with_cors ~status request reqd response_json))

let parse_bot_token_credentials_json json =
  let open Result.Syntax in
  match json with
  | `Assoc fields ->
    let* () = validate_json_object_keys ~allowed:[ "bot_token" ] fields in
    (match List.assoc_opt "bot_token" fields with
     | None -> Error "bot_token is required"
     | Some (`String raw) ->
       let trimmed = String.trim raw in
       if String.length trimmed > 0 && is_valid_slack_token_chars trimmed then
         Ok trimmed
       else
         Error "bot_token must be a non-empty token containing no whitespace"
     | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
       Error "bot_token must be a string")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "request body must be a JSON object"

let parse_empty_delete_body body_str =
  let trimmed = String.trim body_str in
  if String.equal trimmed "" then Ok ()
  else
    match Yojson.Safe.from_string trimmed with
    | exception Yojson.Json_error _ -> Error "invalid json"
    | `Assoc fields -> validate_json_object_keys ~allowed:[] fields
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "request body must be an empty JSON object"

let handle_gate_connector_bot_token_upsert ~label ~with_lock ~write ~reload ~credential_source
    state request reqd =
  Http.Request.read_body_async reqd (fun body_str ->
    match Yojson.Safe.from_string body_str with
    | exception Yojson.Json_error _ ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "invalid json")
    | json ->
      (match parse_bot_token_credentials_json json with
       | Error message ->
         respond_json_value_with_cors ~status:`Bad_request request reqd
           (Channel_gate.error_json message)
       | Ok bot_token ->
         let status, response_json =
           with_lock (fun () ->
             let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
             match write ~base_path ~bot_token with
             | Error (Server_connector_credentials.Write_before_rename detail) ->
               (`Internal_server_error, Channel_gate.error_json detail)
             | Error (Server_connector_credentials.Write_after_rename detail) ->
               ignore (reload () : (unit, string) result);
               (`Internal_server_error, Channel_gate.error_json detail)
             | Ok () ->
               (match reload () with
                | Ok () ->
                  ( `OK
                  , `Assoc
                      [ "ok", `Bool true
                      ; "credential_source", `String (credential_source ())
                      ; "reload_scope", `String "hot_reload"
                      ] )
                | Error detail ->
                  ( `Service_unavailable
                  , Channel_gate.error_json
                      (Printf.sprintf
                         "%s credentials saved, but live gateway reload failed: %s"
                         label detail) )))
         in
         respond_json_value_with_cors ~status request reqd response_json))

let handle_gate_connector_bot_token_delete ~label ~with_lock ~delete ~reload ~credential_source
    state request reqd =
  Http.Request.read_body_async reqd (fun body_str ->
    match parse_empty_delete_body body_str with
    | Error message ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json message)
    | Ok () ->
      let status, response_json =
        with_lock (fun () ->
          let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
          match delete ~base_path with
          | Error detail -> (`Internal_server_error, Channel_gate.error_json detail)
          | Ok removed ->
            (match reload () with
             | Ok () ->
               ( `OK
               , `Assoc
                   [ "ok", `Bool true
                   ; "removed", `Bool removed
                   ; "credential_source", `String (credential_source ())
                   ; "reload_scope", `String "hot_reload"
                   ] )
             | Error detail ->
               ( `Service_unavailable
               , Channel_gate.error_json
                   (Printf.sprintf
                      "%s credentials deleted, but live gateway reload failed: %s"
                      label detail) )))
      in
      respond_json_value_with_cors ~status request reqd response_json)

let parse_slack_shared_credentials_json json =
  let open Result.Syntax in
  match json with
  | `Assoc fields ->
    let* () = validate_json_object_keys ~allowed:[ "app_token"; "bot_token" ] fields in
    let* app_token = parse_slack_token ~field_name:"app_token" ~prefix:"xapp-" fields in
    let* bot_token = parse_slack_token ~field_name:"bot_token" ~prefix:"xoxb-" fields in
    Ok (app_token, bot_token)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "request body must be a JSON object"

let handle_gate_connector_slack_shared_credentials_upsert
    ~(slack : Server_slack_app_token_check.slack) state request reqd =
  Http.Request.read_body_async reqd (fun body_str ->
    match Yojson.Safe.from_string body_str with
    | exception Yojson.Json_error _ ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "invalid json")
    | json ->
      (match parse_slack_shared_credentials_json json with
       | Error message ->
         respond_json_value_with_cors ~status:`Bad_request request reqd
           (Channel_gate.error_json message)
       | Ok (app_token, bot_token) ->
         let status, response_json =
           with_slack_apps_crud_lock (fun () ->
             if Slack_apps.discovery_pending () then
               ( `Service_unavailable
               , Channel_gate.error_json
                   "Slack app discovery has not finished yet; retry after startup completes" )
             else
               let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
               match
                 Server_slack_keeper_apps.find_keeper_app_duplicate_token ~base_path
                   { Server_slack_keeper_apps.app_token; bot_token }
               with
               | Error detail -> (`Service_unavailable, Channel_gate.error_json detail)
               | Ok (Some owner) ->
                 (`Conflict, Channel_gate.error_json (duplicate_token_error_message owner))
               | Ok None ->
                 (* The reload stops the running shared connection, so tokens
                    Slack does not accept must not get as far as the file. *)
                 (match Server_slack_app_token_check.check slack ~app_token ~bot_token with
                  | Error failure -> slack_token_check_response failure
                  | Ok () ->
                    (match
                       Server_connector_credentials.write_slack_shared_tokens
                         ~base_path ~app_token ~bot_token
                     with
                     | Error (Server_connector_credentials.Write_before_rename detail) ->
                       (`Internal_server_error, Channel_gate.error_json detail)
                     | Error (Server_connector_credentials.Write_after_rename detail) ->
                       ignore
                         (Server_slack_in_process_gateway.reload_shared_credentials ()
                          : (unit, string) result);
                       (`Internal_server_error, Channel_gate.error_json detail)
                     | Ok () ->
                       (match Server_slack_in_process_gateway.reload_shared_credentials () with
                        | Ok () ->
                          let source =
                            Env_config_slack.credential_source_to_string
                              (Env_config_slack.shared_credential_source ())
                          in
                          ( `OK
                          , `Assoc
                              [ "ok", `Bool true
                              ; "credential_source", `String source
                              ; "reload_scope", `String "hot_reload"
                              ] )
                        | Error detail ->
                          ( `Service_unavailable
                          , Channel_gate.error_json
                              ("Slack shared credentials saved, but live gateway reload failed: "
                               ^ detail) )))))
         in
         respond_json_value_with_cors ~status request reqd response_json))

let handle_gate_connector_slack_shared_credentials_delete state request reqd =
  Http.Request.read_body_async reqd (fun body_str ->
    match parse_empty_delete_body body_str with
    | Error message ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json message)
    | Ok () ->
      let status, response_json =
        with_slack_apps_crud_lock (fun () ->
          if Slack_apps.discovery_pending () then
            ( `Service_unavailable
            , Channel_gate.error_json
                "Slack app discovery has not finished yet; retry after startup completes" )
          else
            let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
            match Server_connector_credentials.delete_slack_shared_tokens ~base_path with
            | Error detail -> (`Internal_server_error, Channel_gate.error_json detail)
            | Ok removed ->
              (match Server_slack_in_process_gateway.reload_shared_credentials () with
               | Ok () ->
                 let source =
                   Env_config_slack.credential_source_to_string
                     (Env_config_slack.shared_credential_source ())
                 in
                 ( `OK
                 , `Assoc
                     [ "ok", `Bool true
                     ; "removed", `Bool removed
                     ; "credential_source", `String source
                     ; "reload_scope", `String "hot_reload"
                     ] )
               | Error detail ->
                 ( `Service_unavailable
                 , Channel_gate.error_json
                     ("Slack shared credentials deleted, but live gateway reload failed: "
                      ^ detail) )))
      in
      respond_json_value_with_cors ~status request reqd response_json)

let contains_control_chars s =
  String.exists (fun c -> Char.equal c '\n' || Char.equal c '\r' || Char.equal c '\000') s

let parse_imessage_config_json json =
  let open Result.Syntax in
  let allowed =
    [ "reply_mode"; "poll_interval_sec"; "chat_db_path"; "self_chat_guid"; "cursor_path" ]
  in
  match json with
  | `Assoc fields ->
    let* () = validate_json_object_keys ~allowed fields in
    if List.is_empty fields then
      Error "at least one imessage config field is required"
    else
      let rec parse acc = function
        | [] -> Ok (List.rev acc)
        | (field, value) :: rest ->
          (match field with
           | "reply_mode" ->
             (match value with
              | `String raw ->
                if contains_control_chars raw then
                  Error "reply_mode must not contain control characters"
                else
                  let trimmed = String.trim raw in
                  if String.equal trimmed "" then
                    parse (("reply_mode", None) :: acc) rest
                  else
                    (match Channel_gate_imessage_state.parse_reply_mode trimmed with
                     | Ok mode ->
                       let canonical = Channel_gate_imessage_state.reply_mode_to_string mode in
                       parse (("reply_mode", Some (Toml_line_editor.String canonical)) :: acc) rest
                     | Error detail -> Error detail)
              | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
                Error "reply_mode must be a string")
           | "poll_interval_sec" ->
             (match value with
              | `Null -> parse (("poll_interval_sec", None) :: acc) rest
              | `Float seconds ->
                if Float.is_finite seconds && seconds >= 0.5 && seconds <= 300.0 then
                  parse (("poll_interval_sec", Some (Toml_line_editor.Float seconds)) :: acc) rest
                else
                  Error "poll_interval_sec must be between 0.5 and 300 seconds"
              | `Int n ->
                let seconds = float_of_int n in
                if seconds >= 0.5 && seconds <= 300.0 then
                  parse (("poll_interval_sec", Some (Toml_line_editor.Float seconds)) :: acc) rest
                else
                  Error "poll_interval_sec must be between 0.5 and 300 seconds"
              | `Bool _ | `Intlit _ | `String _ | `Assoc _ | `List _ ->
                Error "poll_interval_sec must be a number")
           | "chat_db_path" | "self_chat_guid" | "cursor_path" ->
             (match value with
              | `String raw ->
                if contains_control_chars raw then
                  Error (field ^ " must not contain control characters")
                else
                  let trimmed = String.trim raw in
                  if String.equal trimmed "" then
                    parse ((field, None) :: acc) rest
                  else
                    parse ((field, Some (Toml_line_editor.String trimmed)) :: acc) rest
              | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
                Error (field ^ " must be a string"))
           | unknown -> Error ("unknown field: " ^ unknown))
      in
      parse [] fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "request body must be a JSON object"

let commit_imessage_config ~runtime_path ~edits =
  match Fs_compat.mkdir_p (Filename.dirname runtime_path) with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    Error
      ( `Service_unavailable
      , Channel_gate.error_json
          ("config directory preparation failed: " ^ Printexc.to_string exn) )
  | () ->
    (match
       Runtime.with_config_lock ~runtime_config_path:runtime_path (fun () ->
         let inner =
           match read_optional_runtime_toml ~runtime_path with
           | Error detail ->
             Error
               ( `Service_unavailable
               , Channel_gate.error_json ("runtime.toml read failed: " ^ detail) )
           | Ok current_text ->
             let path = [ Runtime_toml_namespace.(key Imessage) ] in
             let edited =
               List.fold_left
                 (fun acc (key, value) ->
                    match acc with
                    | Error _ as err -> err
                    | Ok text ->
                      Toml_line_editor.edit_nested_scalar text ~path ~key ~value
                      |> Result.map_error Toml_line_editor.nested_edit_error_message)
                 (Ok current_text)
                 edits
             in
             (match edited with
              | Error detail ->
                Error
                  ( `Bad_request
                  , Channel_gate.error_json ("runtime.toml edit refused: " ^ detail) )
              | Ok updated_text ->
                (match Otoml.Parser.from_string_result updated_text with
                 | Error detail ->
                   Error
                     ( `Bad_request
                     , Channel_gate.error_json ("patched runtime.toml invalid: " ^ detail) )
                 | Ok toml ->
                   (match Server_connector_credentials.parse_imessage_runtime_config toml with
                    | Error detail ->
                      Error (`Bad_request, Channel_gate.error_json detail)
                    | Ok runtime_cfg ->
                      (match
                         Runtime.commit_config_text_locked
                           ~runtime_config_path:runtime_path updated_text
                       with
                       | Ok receipt ->
                         Workspace_dataset_event.announce
                           Workspace_dataset_event.Runtime_config;
                         Ok (receipt.Runtime.order, runtime_cfg)
                       | Error (Runtime.Config_commit_refused detail) ->
                         Error
                           ( `Bad_request
                           , Channel_gate.error_json ("runtime.toml rejected: " ^ detail) )
                       | Error (Runtime.Config_commit_write_failed failure) ->
                         Error
                           ( `Service_unavailable
                           , Channel_gate.error_json
                               ("runtime.toml commit failed: "
                                ^ Fs_compat.atomic_replace_failure_to_string failure) )))))
         in
         Ok inner)
     with
     | Ok inner -> inner
     | Error detail ->
       Error
         ( `Service_unavailable
         , Channel_gate.error_json ("runtime config lock failed: " ^ detail) ))

let handle_gate_connector_imessage_config state request reqd =
  Http.Request.read_body_async reqd (fun body_str ->
    match Yojson.Safe.from_string body_str with
    | exception Yojson.Json_error _ ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "invalid json")
    | json ->
      (match parse_imessage_config_json json with
       | Error message ->
         respond_json_value_with_cors ~status:`Bad_request request reqd
           (Channel_gate.error_json message)
       | Ok edits ->
         let status, response_json =
           with_imessage_config_crud_lock (fun () ->
             let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
             let runtime_path =
               Config_dir_resolver.runtime_toml_path_for_base_path ~base_path
             in
             match commit_imessage_config ~runtime_path ~edits with
             | Error err -> err
             | Ok (commit_order, runtime_config) ->
               (match
                  Server_imessage_in_process_gateway.reload_config
                    ~commit_order ~base_path ~runtime_config ()
                with
                | Ok () ->
                  ( `OK
                  , `Assoc
                      [ "ok", `Bool true
                      ; "reload_scope", `String "hot_reload"
                      ] )
                | Error detail ->
                  ( `Service_unavailable
                  , Channel_gate.error_json
                      ("runtime.toml updated, but live iMessage config reload failed: "
                       ^ detail) )))
         in
         respond_json_value_with_cors ~status request reqd response_json))

(** Register all gate routes on the router. *)
let add_gate_keeper_route ~read_candle ~sw ~clock =
  Server_route.get (Server_route.Tool { tool_name = "channel_gate" }) "/api/v1/gate/keepers"
    (handle_gate_keepers ~read_candle ~sw ~clock)

module Gate_roster_for_testing = struct
  let add_route = add_gate_keeper_route
end

let add_routes_with ~slack_app_token_check ~sw ~clock router =
  router
  |> Server_route.post (Server_route.Tool_actor { tool_name = "channel_gate" }) "/api/v1/gate/message" (fun state _submitted_by request reqd ->
         handle_gate_message ~clock state request reqd
       )

  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/gate/health" (fun state request reqd ->
         handle_gate_health state request reqd
       )

  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/gate/status" (fun state request reqd ->
          handle_gate_status state request reqd
        )

  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/gate/connectors" (fun state request reqd ->
         handle_gate_connectors state request reqd
       )

  |> Server_route.get (Server_route.Permission Masc_domain.CanAdmin) "/api/v1/gate/connector/names" (fun state request reqd ->
         handle_gate_connector_names state request reqd
       )

  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/gate/connector/status" (fun state request reqd ->
         handle_gate_connector_status state request reqd
       )

  |> Server_route.get Server_route.Read_auth "/api/v1/gate/events" (fun state request reqd ->
         handle_gate_events state request reqd
       )

  |> add_gate_keeper_route ~read_candle:(Candle_observe.read ~now:Time_compat.now) ~sw ~clock

  |> Server_route.get (Server_route.Tool { tool_name = "channel_gate" }) "/api/v1/gate/keeper-status" (fun state request reqd ->
         handle_gate_keeper_status_by_name ~sw ~clock state request reqd
       )

  |> Server_route.get (Server_route.Tool_observation { tool_name = "channel_gate" }) "/api/v1/gate/keeper-sandbox-status" (fun state request reqd ->
         with_required_workspace_read state
           (fun ~config state request reqd ->
              handle_gate_keeper_status_by_name ~config ~sandbox_observation:true
                ~sw ~clock state request reqd) request reqd
       )

  |> Server_route.get (Server_route.Tool_observation { tool_name = "channel_gate" }) "/api/v1/gate/keeper-kata-name" (fun state request reqd ->
         with_required_workspace_read state (handle_gate_keeper_kata_name ~sw ~clock) request reqd
       )

  |> Server_route.get (Server_route.Token_permission Masc_domain.CanReadState) "/api/v1/gate/keeper-sandbox-logs" (fun state _agent_name request reqd ->
           handle_gate_keeper_sandbox_logs state request reqd)

  |> Server_route.get (Server_route.Token_permission Masc_domain.CanReadState) "/api/v1/gate/keeper-shims" (fun state _agent_name request reqd ->
           handle_gate_keeper_shims state request reqd)

  |> Server_connector_check.add_routes ~clock

  (* Generic connector routes — dispatch by ?name=<connector> *)
  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin) "/api/v1/gate/connector/bind" (fun state request reqd ->
         handle_gate_connector_bind ~sw ~clock state request reqd
       )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin) "/api/v1/gate/connector/unbind" (fun state request reqd ->
         handle_gate_connector_unbind state request reqd
       )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin) "/api/v1/gate/connector/slack/apps" (fun state request reqd ->
         handle_gate_connector_slack_app_upsert ~slack:slack_app_token_check
           state request reqd
       )

  |> Server_route.add (Server_route.Permission Masc_domain.CanAdmin)
       ~path:"/api/v1/gate/connector/slack/apps" ~methods:[ `DELETE ]
       (fun state request reqd ->
          handle_gate_connector_slack_app_delete state request reqd
        )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin)
       "/api/v1/gate/connector/slack/enabled"
       (fun state request reqd ->
          handle_gate_connector_enabled
            ~label:"Slack"
            ~namespace:Runtime_toml_namespace.Slack
            ~with_lock:with_slack_apps_crud_lock
            ~set_enabled:(fun ~commit_order ~enabled () ->
              Server_slack_in_process_gateway.set_enabled ~commit_order ~enabled ())
            state request reqd
        )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin)
       "/api/v1/gate/connector/discord/enabled"
       (fun state request reqd ->
          handle_gate_connector_enabled
            ~label:"Discord"
            ~namespace:Runtime_toml_namespace.Discord
            ~with_lock:with_discord_config_crud_lock
            ~set_enabled:(fun ~commit_order ~enabled () ->
              Server_discord_in_process_gateway.set_enabled ~commit_order ~enabled ())
            state request reqd
        )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin)
       "/api/v1/gate/connector/telegram/enabled"
       (fun state request reqd ->
          handle_gate_connector_enabled
            ~label:"Telegram"
            ~namespace:Runtime_toml_namespace.Telegram
            ~with_lock:with_telegram_config_crud_lock
            ~set_enabled:(fun ~commit_order ~enabled () ->
              Server_telegram_in_process_gateway.set_enabled ~commit_order ~enabled ())
            state request reqd
        )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin)
       "/api/v1/gate/connector/imessage/enabled"
       (fun state request reqd ->
          let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
          handle_gate_connector_enabled
            ~label:"iMessage"
            ~namespace:Runtime_toml_namespace.Imessage
            ~with_lock:with_imessage_config_crud_lock
            ~set_enabled:(fun ~commit_order ~enabled () ->
              Server_imessage_in_process_gateway.set_enabled
                ~commit_order ~base_path ~enabled ())
            state request reqd
        )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin)
       "/api/v1/gate/connector/discord/credentials"
       (fun state request reqd ->
          handle_gate_connector_bot_token_upsert
            ~label:"Discord"
            ~with_lock:with_discord_config_crud_lock
            ~write:Server_connector_credentials.write_discord_bot_token
            ~reload:Server_discord_in_process_gateway.reload_credentials
            ~credential_source:(fun () ->
              Env_config_discord.credential_source_to_string
                (Env_config_discord.credential_source ()))
            state request reqd
        )

  |> Server_route.add (Server_route.Permission Masc_domain.CanAdmin)
       ~path:"/api/v1/gate/connector/discord/credentials" ~methods:[ `DELETE ]
       (fun state request reqd ->
          handle_gate_connector_bot_token_delete
            ~label:"Discord"
            ~with_lock:with_discord_config_crud_lock
            ~delete:Server_connector_credentials.delete_discord_bot_token
            ~reload:Server_discord_in_process_gateway.reload_credentials
            ~credential_source:(fun () ->
              Env_config_discord.credential_source_to_string
                (Env_config_discord.credential_source ()))
            state request reqd
        )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin)
       "/api/v1/gate/connector/telegram/credentials"
       (fun state request reqd ->
          handle_gate_connector_bot_token_upsert
            ~label:"Telegram"
            ~with_lock:with_telegram_config_crud_lock
            ~write:Server_connector_credentials.write_telegram_bot_token
            ~reload:Server_telegram_in_process_gateway.reload_credentials
            ~credential_source:(fun () ->
              Env_config_telegram.credential_source_to_string
                (Env_config_telegram.credential_source ()))
            state request reqd
        )

  |> Server_route.add (Server_route.Permission Masc_domain.CanAdmin)
       ~path:"/api/v1/gate/connector/telegram/credentials" ~methods:[ `DELETE ]
       (fun state request reqd ->
          handle_gate_connector_bot_token_delete
            ~label:"Telegram"
            ~with_lock:with_telegram_config_crud_lock
            ~delete:Server_connector_credentials.delete_telegram_bot_token
            ~reload:Server_telegram_in_process_gateway.reload_credentials
            ~credential_source:(fun () ->
              Env_config_telegram.credential_source_to_string
                (Env_config_telegram.credential_source ()))
            state request reqd
        )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin)
       "/api/v1/gate/connector/slack/shared-credentials"
       (fun state request reqd ->
          handle_gate_connector_slack_shared_credentials_upsert
            ~slack:slack_app_token_check state request reqd
        )

  |> Server_route.add (Server_route.Permission Masc_domain.CanAdmin)
       ~path:"/api/v1/gate/connector/slack/shared-credentials" ~methods:[ `DELETE ]
       (fun state request reqd ->
          handle_gate_connector_slack_shared_credentials_delete state request reqd
        )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin)
       "/api/v1/gate/connector/imessage/config"
       (fun state request reqd ->
          handle_gate_connector_imessage_config state request reqd
        )

let add_routes ~sw ~clock router =
  add_routes_with
    ~slack_app_token_check:(Server_slack_app_token_check.slack_api ~clock)
    ~sw ~clock router
