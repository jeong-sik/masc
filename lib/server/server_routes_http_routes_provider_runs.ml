
open Server_utils

module Http = Http_server_eio

(* Declarations remain separate from the catalog limit and effective context.
   Official clients do not expose an original capability catalog here. *)
let runtime_specification_json (runtime : Runtime_instance.t) =
  let catalog = match runtime.execution with
    | Runtime_execution.Agent_core sealed ->
      Llm_provider.Provider_config.capabilities_for_config_model
        { (Runtime_account_access.api_declaration sealed) with model_capabilities_override = None }
    | Runtime_execution.Codex_app_server _ | Runtime_execution.Claude_code _
    | Runtime_execution.Antigravity_cli _ | Runtime_execution.Acp _ -> None in
  `Assoc [ "runtime_id", `String runtime.id;
    "catalog_context", Json_util.int_opt_to_json
      (Option.bind catalog (fun caps -> caps.Llm_provider.Capabilities.max_context_tokens));
    "catalog_max_output", Json_util.int_opt_to_json
      (Option.bind catalog (fun caps -> caps.Llm_provider.Capabilities.max_output_tokens));
    "model_context", Json_util.int_opt_to_json runtime.model.max_context;
    "provider_context", Json_util.int_opt_to_json runtime.provider.max_context;
    "binding_context", Json_util.int_opt_to_json runtime.binding.max_context ]

exception Provider_usage_history_unavailable of string
exception Keeper_cost_inventory_unavailable of string

let is_standard_keeper_costs_window = function
  | 30 | 60 | 360 | 1440 -> true
  | _ -> false

let compute_keeper_costs_json ~config ~window =
  let keeper_names =
    match Keeper_meta_store.keeper_names_result config with
    | Ok names -> names
    | Error detail -> raise (Keeper_cost_inventory_unavailable detail)
    | exception ((Eio.Io _ | Unix.Unix_error _ | Sys_error _) as exn) ->
        raise (Keeper_cost_inventory_unavailable (Printexc.to_string exn))
  in
  (* Only Keepers whose meta reads have a row. A Keeper whose meta
     is there but does not read is reported once, by the operator
     snapshot's [keepers_unread], which the execution render carries; a
     reader that asks this answer for it finds no row and draws it
     unknown. *)
  let keepers =
    List.filter_map
      (fun name ->
        match Keeper_meta_store.read_meta_presence config name with
        | Ok (Keeper_meta_store.Meta_present m) -> Some m
        | Ok Keeper_meta_store.Meta_absent
        | Ok (Keeper_meta_store.Meta_not_current _)
        | Error _ -> None)
      keeper_names
  in
  (* NDT-OK: request-time clock for a cost window; a dashboard read endpoint, not durable output. *)
  Dashboard_http_keeper.keeper_cost_aggregates_json ~config
    ~keepers ~window_minutes:window ~now_ts:(Unix.gettimeofday ())

let serve_keeper_costs ~(config : Workspace.config) ~window req reqd =
  let compute () = compute_keeper_costs_json ~config ~window in
  try
    if is_standard_keeper_costs_window window then
      let key =
        Server_keeper_cost_broadcast.cache_key ~base_path:config.base_path
          ~window_minutes:window in
      let payload = Dashboard_cache.get_or_compute_payload
        ~preparation:Dashboard_cache.Http_encodings
        key ~ttl:Server_dashboard_http_core_cache.realtime_cache_ttl_s
        (Pool_work.io ~name:__FUNCTION__ compute) in
      Server_cached_read_http.respond ~request:req reqd payload
    else
      let prepared = Executor_pool_ref.submit_or_inline ~name:__FUNCTION__
        (fun () -> Server_cached_read_http.prepare_json (compute ())) in
      Server_cached_read_http.respond_prepared ~request:req reqd prepared
  with Keeper_cost_inventory_unavailable detail ->
    Log.Keeper.warn "dashboard keeper costs: inventory unread: %s" detail;
    Http.Response.json_value ~status:`Service_unavailable ~compress:false
      ~extra_headers:[ "cache-control", "no-store" ] ~request:req
      (`Assoc [ "ok", `Bool false; "error", `String "Keeper inventory is unavailable" ]) reqd

module Sample = Runtime_token_sample
module Receipt = Runtime_sample_receipt

let sample_json ?(headers = []) req reqd status value =
  Http.Response.json_value ~status ~compress:false
    ~extra_headers:(("cache-control", "no-store") :: headers) ~request:req value reqd

let sample_error req reqd status detail =
  sample_json req reqd status (`Assoc ["error", `String detail])

let with_sample_operator req reqd handle =
  let authorized = match Server_auth_context.current () with
    | Some { Server_auth_context.caller; state } -> Server_auth_context.is_local_operator_session ~state caller
    | None -> false in
  if not authorized then sample_error req reqd `Forbidden "Sampling requires the workspace's local operator session."
  else match Runtime_account_access.host_access_for Operator_call with
    | Error Runtime_account_access.Host_not_shared ->
      sample_error req reqd `Forbidden "The local operator cannot use the configured host accounts."
    | Error Host_unpublished -> sample_error req reqd `Service_unavailable "The workspace runtime is not ready."
    | Ok _ -> handle ()

let receipt_error req reqd = function
  | Receipt.Different_input -> sample_error req reqd `Conflict "This request ID already belongs to different sample input."
  | Receipt.Storage_unavailable -> sample_error req reqd `Service_unavailable "The workspace sample receipt is unavailable."

let sample_receipt state req reqd =
  with_sample_operator req reqd (fun () ->
    match Uri.query (Uri.of_string req.Httpun.Request.target) with
    | ["request_id", [raw]] ->
      (match Receipt.id_of_string raw with
       | Error detail -> sample_error req reqd `Bad_request detail
       | Ok id ->
         let root = Workspace.masc_dir (Mcp_server.workspace_config state) in
         match Receipt.find ~root id with
         | Ok (Some receipt) -> sample_json req reqd `OK (Receipt.to_json receipt)
         | Ok None -> sample_error req reqd `Not_found "No sample receipt exists for this request ID."
         | Error error -> receipt_error req reqd error)
    | _ -> sample_error req reqd `Bad_request "Supply one request_id query parameter.")

let stream_sample ~sw ~net ~clock reqd ticket dispatch =
  let headers = Httpun.Headers.of_list
    (Http.Response.scoped_headers () @ Server_sse_headers.stream Private_no_store) in
  let response = Server_sse_response.respond ~sw ~clock ~flush_headers_immediately:true
      ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
      reqd (Httpun.Response.create ~headers `OK) in
  Server_sse_response.serve ~sw response (fun () ->
    let exception Disconnected in
    let send name payload =
      match Server_sse_response.send response (Sse_wire.format_event_yojson ~event_type:name payload) with
      | Server_sse_response.Written -> ()
      | Closed | Stalled -> raise Disconnected in
    try
      let success = Eio.Switch.run (fun sample_sw ->
        Sample.run ~sw:sample_sw ~net ~emit:(send "sample") dispatch) in
      match Eio.Cancel.protect (fun () -> Receipt.finish ticket ~success) with
      | Ok () -> send "finished" (`Bool success)
      | Error _ -> Log.Server.error "Could not persist the hosted sample verdict"
    with Disconnected -> ())

let submit_sample ~sw ~net ~clock ~root req reqd id input =
  let digest = Sample.input_digest input in
  let existing receipt =
    if Receipt.matches_input receipt digest then
      sample_json ~headers:["location", Sample.receipt_url id] req reqd `See_other (Receipt.to_json receipt)
    else receipt_error req reqd Receipt.Different_input in
  match Sample.check_published_source ~request_id:id input with
  | Ok dispatch ->
    (match Receipt.admit ~root id ~input:digest with
     | Error error -> receipt_error req reqd error
     | Ok (Receipt.Existing receipt) -> existing receipt
     | Ok (Receipt.Fresh ticket) -> stream_sample ~sw ~net ~clock reqd ticket dispatch)
  | Error detail ->
    (* A stale configuration cannot start a sample. It may identify an
       already admitted one whose configuration has since changed. *)
    match Receipt.find ~root id with
    | Error error -> receipt_error req reqd error
    | Ok (Some receipt) -> existing receipt
    | Ok None -> sample_error req reqd `Conflict detail

let token_sample ~sw state req reqd =
  with_sample_operator req reqd (fun () ->
    match Eio_context.get_net_opt (), Eio_context.get_clock_opt () with
    | Some net, Some clock ->
      Http.Request.read_body_async reqd (fun body ->
        let parsed = try Sample.of_json (Yojson.Safe.from_string body)
          with Yojson.Json_error detail -> Error detail in
        match parsed with
        | Error detail -> sample_error req reqd `Bad_request detail
        | Ok (id, input) ->
          let root = Workspace.masc_dir (Mcp_server.workspace_config state) in
          submit_sample ~sw ~net ~clock ~root req reqd id input)
    | _ -> sample_error req reqd `Service_unavailable "The workspace runtime is not ready.")

let add_routes ~sw router =
  router
  |> Server_provider_dispatch_http.add_routes
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin)
       Sample.path (fun state _actor req reqd -> token_sample ~sw state req reqd)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin)
       Sample.receipt_path (fun state _actor req reqd -> sample_receipt state req reqd)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/providers" (fun _state req reqd ->
         let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
         Http.Response.json_value ~compress:true ~request:req json reqd
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/models/metrics" (fun state req reqd ->
         match Server_model_metrics_stream.request req with
         | Error detail -> Http.Response.json_value ~status:`Bad_request
             (`Assoc ["error", `String detail]) reqd
         | Ok request ->
         let scope = Mcp_server.workspace_scope state in
         let result = Pool_work.submit (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
           Server_model_metrics_stream.read_workspace_rest_snapshot ~scope ~request
             ~now:(Time_compat.now ()))) in
         match result with
         | Ok snapshot ->
           Server_model_metrics_stream.respond_workspace_rest_snapshot ~state ~now:Time_compat.now
             ~respond:(fun json ->
               let response, body = Http.Response.prepare_json ~compress:true ~request:req
                   ~extra_headers:(Http.Response.scoped_headers ()) (Yojson.Safe.to_string json) in
               Http_reqd.try_respond_with_string reqd response body)
             snapshot
         | Error detail -> Http.Response.json_value ~status:`Service_unavailable ~request:req
             (`Assoc ["error", `String detail]) reqd
       )
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/runtime/metrics" (fun state _agent req reqd ->
         let base_path = (Mcp_server.workspace_config state).base_path in
         (* The history keeps each file's rows between reads, so a read after
            a runtime_metrics push reads only the rows written since; the first
            read of a file reads it whole, on a worker. *)
         match
           Executor_pool_ref.submit_or_inline ~name:__FUNCTION__ (fun () ->
             (* NDT-OK: request-time clock for a trailing window read. *)
             Server_runtime_metrics.read ~base_path ~now:(Unix.gettimeofday ()))
         with
         | history ->
           let _, _, runtimes = Runtime.get_default_route_and_runtimes () in
           let json = `Assoc [ "history", history;
             "specifications", `List (List.map runtime_specification_json runtimes) ] in
           Http.Response.json_value ~compress:true ~request:req json reqd
         | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
         | exception exn ->
           Log.Server.warn "runtime history read failed: %s" (Printexc.to_string exn);
           Http.Response.json_value ~status:`Service_unavailable ~request:req
             (`Assoc [ "error", `String "runtime history unavailable" ]) reqd)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/keeper-costs" (fun state req reqd ->
         match
           Dashboard_http_keeper_feeds.keeper_costs_window_of_query
             (query_param req "window")
         with
         | Error message ->
             Http.Response.json_value ~status:`Bad_request ~request:req
               (`Assoc [ ("ok", `Bool false); ("error", `String message) ])
               reqd
         | Ok window ->
             serve_keeper_costs ~config:(Mcp_server.workspace_config state) ~window req reqd)
  (* Usage history of the operator's accounts: admin only, like the account
     read it joins by [scope_id] (RFC operator-quota-under-accounts §4.2). *)
  |> Server_route.get (Server_route.Token_permission Server_provider_usage_history.read_permission) "/api/v1/dashboard/provider-usage-history" (fun state _agent_name req reqd ->
         (* The window is parsed here, once; [read] takes the variant and has
            no count of its own to check. *)
         let window =
           match query_param req "days" with
           | None -> Some Server_provider_usage_history.Fourteen_days
           | Some raw ->
               Option.bind (int_of_string_opt raw)
                 Server_provider_usage_history.window_of_days
         in
         match window with
         | None ->
             Http.Response.json_value ~status:`Bad_request ~compress:true ~request:req
               (`Assoc [ "ok", `Bool false
                       ; "error", `String "days must be 1, 7, or 14" ])
               reqd
         | Some window ->
             let now = Unix.gettimeofday () in
             if Server_provider_usage_history.has_failure_in_window ~now ~window then
               Http.Response.json_value ~status:`OK ~compress:true ~request:req
                 (`Assoc
                    [ "state", `String "unavailable"
                    ; "reason", `String "provider usage history incomplete: a report could not be stored"
                    ])
                 reqd
             else
               let config = Mcp_server.workspace_config state in
               let utc_day = int_of_float (floor (now /. Masc_time_constants.day)) in
               let write_gen = Server_provider_usage_history.write_generation () in
               let key =
                 Printf.sprintf "provider_usage_history:%s:%d:%d:%d"
                   config.base_path
                   (Server_provider_usage_history.days_of_window window)
                   utc_day
                   write_gen
               in
               (match
                  Dashboard_cache.get_or_compute_payload
                    ~preparation:Dashboard_cache.Http_encodings
                    key ~ttl:Server_dashboard_http_core_cache.live_cache_ttl_s
                    (Pool_work.io ~name:__FUNCTION__ (fun () ->
                       (* NDT-OK: request-time clock for a read-only history window. *)
                       match
                         Server_provider_usage_history.read config
                           ~now:(Unix.gettimeofday ()) ~window
                       with
                       | Ok json -> json
                       | Error detail -> raise (Provider_usage_history_unavailable detail)))
                with
                | payload -> Server_cached_read_http.respond ~request:req reqd payload
                | exception Provider_usage_history_unavailable detail ->
                    Http.Response.json_value ~status:`OK ~compress:true ~request:req
                      (`Assoc [ "state", `String "unavailable"; "reason", `String detail ])
                      reqd
                | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
                | exception exn ->
                    Log.Server.warn "provider usage history crashed: %s"
                      (Printexc.to_string exn);
                    Http.Response.json_value ~status:`OK ~compress:true ~request:req
                      (`Assoc
                         [ "state", `String "unavailable"
                         ; "reason", `String "provider usage history store unavailable"
                         ])
                      reqd)
       )
