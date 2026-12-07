(* server_routes_http_routes_dashboard — dashboard route registration.

   Setup (module aliases, helpers, handlers) and telemetry endpoint
   extracted to Server_routes_http_routes_dashboard_setup as part of
   godfile near-threshold split. *)

open Server_auth
open Server_dashboard_http
open Server_routes_http_common
open Server_routes_http_keeper_stream

include Server_routes_http_routes_dashboard_setup

module Official_client_session = Server_dashboard_official_client_session
module Official_client_probe = Server_dashboard_official_client_probe
module Keeper_api_types = Server_dashboard_http_keeper_api_types

let config_cache_ttl_s = Server_dashboard_http_core_cache.config_cache_ttl_s
let standard_cache_ttl_s = Server_dashboard_http_core_cache.standard_cache_ttl_s
let exact_lane_run_permission = Masc_domain.CanAdmin
let runtime_probe_read_permission = Masc_domain.CanReadState

(* The panel draws a table; a page an operator can actually scan is ~50 rows.
   The ceiling exists so a caller cannot ask for the whole store back and
   reinstate the 246 MB response this paging replaced. *)
let exact_lane_run_page_default = 50
let exact_lane_run_page_max = 200
let exact_lane_run_detail_prefix = "/api/v1/dashboard/exact-lane-runs/"

let respond_goal_tree_workspace_refusal req reqd error =
  let json, status = Server_auth.read_workspace_precondition_error_response error in
  (* This bounded refusal must not queue behind a busy read pool. *)
  let body, headers = Http_response_payload.compress_body
    ~accept_encoding:(Http_response_payload.accept_encoding_fields
      (Httpun.Headers.get_multi req.Httpun.Request.headers "accept-encoding"))
    (Yojson.Safe.to_string json) in
  let admitted_name = fst Workspace.read_precondition_admission_header in
  let other_headers = Http.Response.scoped_headers () |> List.filter (fun (name, _) ->
    not (String.equal (String.lowercase_ascii name) admitted_name)) in
  Http.Response.with_scoped_headers other_headers (fun () ->
    Http.Response.bytes ~status ~headers:(headers @ public_read_cors_headers req)
      ~content_type:"application/json; charset=utf-8" body reqd)
;;

let fusion_run_list_response ~reader ~reads_keeper ~registry =
  Server_dashboard_fusion_run_projection.list_response
    ~reader
    ~reads_keeper
    ~generated_at:(Masc_domain.now_iso ())
    ~registry
;;

let fusion_run_detail_response ~reader ~reads_keeper ~registry ~path =
  Server_dashboard_fusion_run_projection.detail_response
    ~reader
    ~reads_keeper
    ~generated_at:(Masc_domain.now_iso ())
    ~registry
    ~path
;;

let respond_dashboard_ok ?request reqd =
  Http.Response.json_value ?request ~compress:true
    (`Assoc [ ("ok", `Bool true) ])
    reqd

let respond_official_client_session_result request reqd = function
  | Ok json -> Http.Response.json_value ~compress:true ~request json reqd
  | Error
      ({ Official_client_session.kind; code; message } :
        Official_client_session.error) ->
    let status =
      match kind with
      | Bad_request -> `Bad_request
      | Conflict -> `Conflict
      | Service_unavailable -> `Service_unavailable
    in
    Http.Response.json_value
      ~status
      ~request
      (`Assoc
        [ "schema", `String "masc.dashboard.official-client-session.error.v1"
        ; "ok", `Bool false
        ; "error_code", `String code
        ; "error", `String message
        ])
      reqd

let respond_official_client_probe_result request reqd = function
  | Ok json -> Http.Response.json_value ~compress:true ~request json reqd
  | Error
      ({ Official_client_probe.kind; code; message } : Official_client_probe.error) ->
    let status =
      match kind with
      | Bad_request -> `Bad_request
      | Not_found -> `Not_found
      | Service_unavailable -> `Service_unavailable
    in
    Http.Response.json_value
      ~status
      ~request
      (`Assoc
        [ "schema", `String "masc.dashboard.official-client-probe.error.v1"
        ; "ok", `Bool false
        ; "error_code", `String code
        ; "error", `String message
        ])
      reqd

let execute_output_keeper ~prefix path =
  match Server_utils.extract_path_param ~prefix path with
  | None -> None
  | Some encoded ->
    let keeper = Uri.pct_decode encoded |> String.trim in
    if String.equal keeper "" then None else Some keeper
;;

let handle_execute_output_stream ~sw ~clock _state req inner_reqd =
       let path = Http.Request.path req in
       let keeper =
         match
           execute_output_keeper
             ~prefix:"/api/dashboard/execute-output/"
             path
         with
         | Some value -> Some value
         | None ->
           execute_output_keeper
             ~prefix:"/api/v1/dashboard/execute-output/"
             path
       in
       match keeper with
       | None ->
         Keeper_api_types.respond_error
           ~status:`Bad_request
           ~request:req
           inner_reqd
           "keeper path parameter is required"
       | Some keeper_name when not (Keeper_config.validate_name keeper_name) ->
         Keeper_api_types.respond_error
           ~status:`Bad_request
           ~request:req
           inner_reqd
           "invalid keeper name"
       | Some keeper_name ->
         Server_auth_gate_wrappers.with_keeper_access
           inner_reqd
           ~scope:Server_auth_context.Private_read
           ~keeper:keeper_name
           (fun () ->
         match Server_keeper_event_readers.current () with
         | None -> Server_auth_gate_wrappers.respond_request_authority_missing inner_reqd
         | Some admission ->
         (* Who reads the Keeper can change while the stream is open (RFC
            keeper-events-reach-their-readers D6), so every frame after the
            first is judged again. *)
         let reads_now () = Server_keeper_event_readers.reads_keeper admission ~keeper:keeper_name in
         let headers =
           Httpun.Headers.of_list
             (Server_sse_headers.stream Private_no_store
              @ Http.Response.scoped_headers ()
              @ public_read_cors_headers req)
         in
         let response =
           Server_sse_response.respond ~sw ~clock
             ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
             inner_reqd (Httpun.Response.create ~headers `OK)
         in
         let write_string data =
           match Server_sse_response.send response data with
           | Server_sse_response.Written -> true
           | Closed | Stalled -> false
         in
         let write_json json =
           write_string (Dashboard_execute_output.sse_frame json)
         in
         let subscriber = Dashboard_execute_output.subscribe ~keeper_name in
         (* The handler must return to the HTTP driver before awaiting a
            flush, so the frames go out from a fiber of the response
            ([Server_sse_response.serve]). The subscriber is installed first
            so that events arriving while the first frame is in flight remain
            observable. The response ends the loop when its client is gone,
            and the subscriber goes once the loop has ended. *)
         Server_sse_response.serve ~sw response
           ~release:(fun () -> Option.iter Dashboard_execute_output.unsubscribe subscriber)
           (fun () ->
              match subscriber with
              | None ->
                ignore (write_json (Dashboard_execute_output.event_json ~keeper_name) : bool)
              | Some subscriber ->
                let wrote_initial =
                  write_string
                    (Sse_wire.retry_frame ~milliseconds:sse_dashboard_retry_backoff_ms)
                  && write_json (Dashboard_execute_output.initial_event_json subscriber)
                in
                if wrote_initial then (
                  (* The response writes the keepalive while no event comes. *)
                  let rec loop () =
                    let event = Dashboard_execute_output.take_event subscriber in
                    if reads_now () && write_json (Dashboard_execute_output.stream_event_json event)
                    then loop ()
                  in
                  loop ())))

module For_testing = struct
  include Server_routes_http_routes_runtime_config.For_testing

  let exact_lane_run_permission = exact_lane_run_permission
  let runtime_probe_read_permission = runtime_probe_read_permission
  let fusion_run_detail_response = fusion_run_detail_response
  let fusion_run_list_response = fusion_run_list_response
end

(* The tool-quality read index could not be read; carries the index's detail
   across the cache compute boundary to the route below. *)
exception Tool_quality_log_unavailable of string
exception Workspace_memory_inventory_unavailable of string
exception Workspace_memory_ledger_unavailable of string

module Shell_http_key = struct
  type t = bool

  let equal = Bool.equal
  let hash = Hashtbl.hash
end

module Shell_http_tbl = Hashtbl.Make (Shell_http_key)

type cached_shell_http_entry = {
  base_shell : Yojson.Safe.t;
  etag : string;
  encoded : Http_response_payload.prepared;
}

let shell_http_cache_mu = Stdlib.Mutex.create ()
let shell_http_cache : cached_shell_http_entry Shell_http_tbl.t = Shell_http_tbl.create 4
let shell_http_cache_max = 8

let respond_shell_snapshot ~light ~timing ~req reqd base_shell =
  let key = light in
  let entry =
    match
      Stdlib.Mutex.protect shell_http_cache_mu (fun () ->
        match Shell_http_tbl.find_opt shell_http_cache key with
        | Some cached when cached.base_shell == base_shell -> Some cached
        | Some _ | None -> None)
    with
    | Some cached -> cached
    | None ->
      let raw = Yojson.Safe.to_string base_shell in
      let etag = Http.Response.weak_etag_value raw in
      let encoded = Http_response_payload.prepare raw in
      let built = { base_shell; etag; encoded } in
      Stdlib.Mutex.protect shell_http_cache_mu (fun () ->
        if Shell_http_tbl.length shell_http_cache >= shell_http_cache_max
           && not (Shell_http_tbl.mem shell_http_cache key)
        then Shell_http_tbl.clear shell_http_cache;
        Shell_http_tbl.replace shell_http_cache key built);
      built
  in
  let body, enc_headers =
    Http_response_payload.select_prepared
      ~accept_encoding:(Http_response_payload.accept_encoding_fields
        (Httpun.Headers.get_multi req.Httpun.Request.headers "accept-encoding"))
      entry.encoded
  in
  Http.Response.json_lazy ~compress:false ~request:req ~etag:entry.etag
    ~extra_headers:(enc_headers @ Server_timing.extra_header timing)
    (fun () -> body) reqd

let add_routes ~sw ~clock router =
  router
  (* POST /api/v1/broadcast - HTTP API for external tools *)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanBroadcast) "/api/v1/broadcast" (fun state agent_name _req reqd ->
         Http.Request.read_body_async reqd (fun body_str ->
           handle_broadcast state agent_name reqd body_str
         )
       )
  |> Server_route.prefix_get Server_route.Read_auth
       "/api/dashboard/execute-output/"
       (handle_execute_output_stream ~sw ~clock)
  |> Server_route.prefix_get Server_route.Read_auth
       "/api/v1/dashboard/execute-output/"
       (handle_execute_output_stream ~sw ~clock)

  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/shell" (fun state req reqd ->
         let light = Server_utils.bool_query_param req "light" ~default:false in
         let timing = Server_timing.create () in
         let config = Mcp_server.workspace_config state in
         (* Wait-free pre-encoded read via [Dashboard_snapshot.shell_for_config]
            when the refresh fiber has published; falls back to
            [select_shell_json] for first-request cold start. *)
         match Dashboard_snapshot.shell_for_config config with
         | Some (full, trimmed) ->
           let base_shell =
             Server_timing.measure timing (Server_timing.Custom "snapshot_read")
               (fun () -> if light then trimmed else full)
           in
           respond_shell_snapshot ~light ~timing ~req reqd base_shell
         | None ->
           let json =
             Server_dashboard_snapshot_select.select_shell_json
               ?clock:state.Mcp_server.clock ~request:req
               ~timing ~light config
           in
           Http.Response.json_value ~compress:true ~request:req ~extra_headers:(Server_timing.extra_header timing) json reqd
       )
  |> Server_route.get (Server_route.Permission Masc_domain.CanReadState)
       "/api/v1/dashboard/keeper-groups" (fun state req reqd ->
         let config = Mcp_server.workspace_config state in
         let json = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
           Server_dashboard_http_core.configured_keeper_groups_json config)
         in
         Http.Response.json_value ~compress:true ~request:req json reqd)
  (* read-only snapshot of the in-memory fusion run registry
     (in-progress + recently completed). The fusion panel fetches this on load and
     re-fetches on the [fusion_run_status] SSE event. Registry reads are O(runs)
     in-memory, so no Dashboard_cache layer; each run serializes through the shared
     Fusion_run_registry.run_to_yojson so the shape matches the SSE delta. *)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/fusion-runs" (fun state req reqd ->
         Server_auth.with_board_access (fun reader _actor ->
         let json =
           fusion_run_list_response
             ~reader
             ~reads_keeper:(Server_auth_context.current_private_reader ())
             ~registry:(Fusion_run_registry.global ())
         in
         Http.Response.json_value ~compress:true ~request:req json reqd
       ))
  |> Server_route.prefix_get Server_route.Ready_read_signed_in
       Server_dashboard_fusion_run_projection.detail_prefix
       (fun state req reqd ->
         Server_auth.with_board_access (fun reader _actor ->
         let status, json =
           fusion_run_detail_response
             ~reader
             ~reads_keeper:(Server_auth_context.current_private_reader ())
             ~registry:(Fusion_run_registry.global ())
             ~path:(Http.Request.path req)
         in
         Http.Response.json_value
           ~status:(status :> Httpun.Status.t)
           ~compress:true
           ~request:req
           json
           reqd
       ))
  (* read-only snapshot of the completion-authority review registry
     (in-progress + recently completed). Sibling of the fusion route above and
     shaped identically; each run serializes through the shared
     Verification_run_registry.run_to_yojson so the panel and any later SSE delta
     read one shape. Registry reads are O(runs) in-memory, so no Dashboard_cache
     layer. *)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/verification-runs" (fun _state req reqd ->
         let runs =
           Verification_run_registry.list_runs (Verification_run_registry.global ())
         in
         let json =
           `Assoc
             [ ("generated_at", `String (Masc_domain.now_iso ()))
             ; ("count", `Int (List.length runs))
             ; ("runs", `List (List.map Verification_run_registry.run_to_yojson runs))
             ]
         in
         Http.Response.json_value ~compress:true ~request:req json reqd
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/goal-verification-runs" (fun _state req reqd ->
         let runs =
           Goal_verification_run_registry.list_runs
             (Goal_verification_run_registry.global ())
         in
         let json =
           `Assoc
             [ ("generated_at", `String (Masc_domain.now_iso ()))
             ; ("count", `Int (List.length runs))
             ; ( "runs"
               , `List
                   (List.map
                      Goal_verification_run_registry.row_to_yojson
                      runs) )
             ]
         in
         Http.Response.json_value ~compress:true ~request:req json reqd
       )
  (* One bounded, read-only join of lane admission and retained observations.
     Unlike the paged run endpoint below this always names every standalone
     lanes, including configured lanes with no currently retained run. *)
  |> Server_route.get (Server_route.Token_permission exact_lane_run_permission) "/api/v1/dashboard/standalone-lanes" (fun _state _agent_name req reqd ->
            Http.Response.json_value
              ~compress:true
              ~request:req
              (Server_standalone_lane_projection.snapshot_json ())
              reqd)
  |> Server_route.get (Server_route.Token_permission exact_lane_run_permission) "/api/v1/lanes" (fun state _agent_name req reqd ->
            Server_lane_inventory.snapshot ~config:(Mcp_server.workspace_config state)
            |> Server_lane_inventory.to_json
            |> fun json -> Http.Response.json_value ~compress:true ~request:req json reqd)
  (* Paged, and without detail payloads. [lane=] and [run_kind=] filter BEFORE pagination so
     the Verifier's task/Goal review registries cannot be hidden behind a busy
     Librarian window. Serving every exact-output payload made this response
     246 MB for 5,908 runs; [exact-lane-runs/<run_id>] carries the exact prompt
     or retained review/tool evidence for the one run an operator opened. *)
  |> Server_route.get (Server_route.Token_permission exact_lane_run_permission) "/api/v1/dashboard/exact-lane-runs" (fun _state _agent_name req reqd ->
         let limit =
           Server_utils.int_query_param req "limit" ~default:exact_lane_run_page_default
           |> Server_utils.clamp ~min_v:1 ~max_v:exact_lane_run_page_max
         in
         (* Both halves of the cursor or neither: a started_at without its
            run_id cannot break a tie, and silently paging from a half-given
            boundary would skip runs recorded in the same float second. *)
         let before =
           match
             ( Option.bind (Server_utils.query_param req "before_started_at") float_of_string_opt
             , Server_utils.query_param req "before_run_id" )
           with
           | Some started_at, Some run_id when not (String.equal (String.trim run_id) "") ->
             Ok (Some (started_at, run_id))
           | None, None -> Ok None
           | _ -> Error "before_started_at and before_run_id must be given together"
         in
         let lane =
           Option.bind
             (Server_utils.query_param req "lane" |> Option.map String.trim)
             (fun value -> if String.equal value "" then None else Some value)
         in
         let run_kind =
           match Server_utils.query_param req "run_kind" with
           | None -> Ok None
           | Some value ->
             Server_standalone_lane_projection.run_kind_of_string value
             |> Result.map Option.some
         in
         match before, run_kind with
         | Error message, _ | _, Error message ->
           Keeper_api_types.respond_error ~request:req reqd message
         | Ok before, Ok run_kind ->
           (match
              Server_standalone_lane_projection.recent_run_page_json
                ~limit ~before ~lane ~run_kind
            with
            | Error message ->
              Keeper_api_types.respond_error ~request:req reqd message
            | Ok json ->
              Http.Response.json_value ~compress:true ~request:req json reqd)
       )
  |> Server_route.prefix_get (Server_route.Token_permission exact_lane_run_permission) "/api/v1/dashboard/exact-lane-runs/" (fun _state _agent_name req reqd ->
         let run_id =
           String.length exact_lane_run_detail_prefix
           |> fun offset ->
           let target = Uri.path (Uri.of_string req.Httpun.Request.target) in
           if String.length target <= offset
           then ""
           else String.sub target offset (String.length target - offset)
         in
         let run_id = Uri.pct_decode run_id in
         if String.equal (String.trim run_id) ""
         then Keeper_api_types.respond_error ~request:req reqd "run_id is required"
         else (
           match Server_standalone_lane_projection.run_detail_json ~run_id with
           | Server_standalone_lane_projection.Detail_not_found ->
             Keeper_api_types.respond_error
               ~status:`Not_found
               ~request:req
               reqd
               ("no retained standalone lane run named " ^ run_id)
           | Server_standalone_lane_projection.Detail_ambiguous ->
             Keeper_api_types.respond_error
               ~status:`Internal_server_error
               ~request:req
               reqd
               ("multiple standalone run registries contain " ^ run_id)
           | Server_standalone_lane_projection.Detail_found json ->
             Http.Response.json_value
               ~compress:true
               ~request:req
               json
               reqd)
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/workspace" handle_dashboard_workspace
  |> Server_routes_http_routes_setup.add_routes
  |> Server_route.get (Server_route.Permission runtime_probe_read_permission) "/api/v1/dashboard/runtime-probe" (fun _state req reqd ->
       let force = Server_utils.bool_query_param req "force" ~default:false in
       let json = dashboard_runtime_probe_http_json ~force () in
       Http.Response.json_value ~compress:true ~request:req json reqd)
  (* Structured, already-resolved runtime defaults / model routing for the
     Settings surface. Read-only projection of the runtime.toml SSOT
     singletons (no credentials, no raw TOML), so a public read mirrors the
     other dashboard read surfaces. *)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/runtime-defaults" (fun _state req reqd ->
         let prepared = Server_dashboard_runtime_defaults_json.current_prepared () in
         Server_cached_read_http.respond_prepared ~request:req reqd prepared)
  (* Single resolved-runtime document (bugs #14/#15/#36): effective
     max-context + source per runtime, configured lanes, and the full
     keeper fleet joined against [runtime.assignments] with the
     [runtime].default rider made explicit. Read-only projection, same
     public-read posture as /api/v1/dashboard/runtime-defaults. *)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/runtime/resolved" (fun state req reqd ->
         let json =
           Server_dashboard_runtime_resolved_json.build
             ~generated_at_iso:(Masc_domain.now_iso ())
             ~config:(Mcp_server.workspace_config state)
         in
         Http.Response.json_value ~compress:true ~request:req json reqd)
  (* The operator's accounts: where each credential lives and the usage
     windows its provider reported. Admin only (RFC
     operator-quota-under-accounts §4.2); the public document above names no
     account. *)
  |> Server_route.get (Server_route.Token_permission Server_provider_usage_history.read_permission) "/api/v1/runtime/accounts" (fun _state _agent_name req reqd ->
         let json =
           Server_dashboard_runtime_resolved_json.build_accounts
             ~generated_at_iso:(Masc_domain.now_iso ())
         in
         Http.Response.json_value ~compress:true ~request:req json reqd)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/runtime/sessions/official-client" (fun state _agent_name req reqd ->
           let keeper_name =
             Option.value
               (Server_utils.query_param req "keeper_name")
               ~default:""
           in
           let base_path = (Mcp_server.workspace_config state).base_path in
           respond_official_client_session_result
             req
             reqd
             (Official_client_session.snapshot ~base_path ~keeper_name))
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/runtime/official-client/probe" (fun state _agent_name req reqd ->
           Http.Request.read_body_async reqd (fun body ->
             let base_path = (Mcp_server.workspace_config state).base_path in
             respond_official_client_probe_result
               req
               reqd
               (Official_client_probe.probe_body ~base_path ~body)))
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/runtime/sessions/official-client/resolve" (fun state agent_name req reqd ->
           Http.Request.read_body_async reqd (fun body ->
             respond_official_client_session_result
               req
               reqd
               (Official_client_session.resolve_body
                  ~config:(Mcp_server.workspace_config state)
                  ~actor:agent_name
                  ~body)))
  |> Server_routes_http_routes_skills.add_routes
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/async-requests" (fun state _agent_name req reqd ->
           Http.Response.json_value
             ~compress:true
             ~request:req
             (Server_async_request_observability.project
                ~base_path:(Mcp_server.workspace_config state).base_path)
             reqd)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/async-requests/status" (fun state _agent_name req reqd ->
           let query = Uri.query (Uri.of_string req.Httpun.Request.target) in
           let values key = List.concat_map (fun (name,values) ->
             if String.equal name key then values else []) query in
           let payload = match values "submitted_by",values "request_id" with
             | [submitted_by],[request_id] ->
               Server_async_request_observability.project_request
                 ~base_path:(Mcp_server.workspace_config state).base_path ~submitted_by ~request_id
             | _ -> `Assoc ["schema",`String "masc.async-request-status/v1";
                 "status",`String "rejected";"reason",`String "single_submitted_by_and_request_id_required"] in
           Http.Response.json_value ~compress:true ~request:req payload reqd)
  |> Server_routes_http_routes_runtime_config.add_routes
  (* Phase 1 Action 2 — live Dashboard_cache state surface.  Renders
     hit_ratio, in-flight compute count, per-entry ttl_remaining, and
     timeout-circuit-open counts so operators can correlate slow endpoints
     (Server-Timing header) with cache contention without external telemetry.
     Read-only; no env tuning side-effect. *)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/cache-stats" (fun _state req reqd ->
         let json = Dashboard_cache.stats () in
         Http.Response.json_value ~compress:true ~request:req json reqd
       )
  |> Server_route.get (Server_route.Permission Masc_domain.CanAdmin) "/api/v1/dashboard/logs" (fun state req reqd ->
         match Server_logs_query.of_request req with
         | Error json ->
           Http.Response.json_value ~status:`Bad_request ~compress:true ~request:req json reqd
         | Ok query ->
           let config = Mcp_server.workspace_config state in
           (match Server_logs_query.installation_param req with
            | None ->
              let entries = Server_logs_query.read query in
              (* Bounds read after the slice: seqs are monotonic, so the
                 window can only have grown — never claims more history
                 than the slice actually had available. *)
              let ring_bounds = Log.Ring.bounds () in
              let json = Server_logs_query.to_json ~config query ~ring_bounds entries in
              Http.Response.json_value ~compress:true ~request:req json reqd
            | Some installation ->
              (* One installation's rows are rare among the rest, so they are
                 read from yesterday's and today's daily files, which keep
                 what the ring evicted or did not restore. *)
              (match Server_logs_query.installation_conflicts query with
               | _ :: _ as params ->
                 Http.Response.json_value ~status:`Bad_request ~compress:true ~request:req
                   (`Assoc
                     [ "error", `String "installation_query_conflict"
                     ; ( "message"
                       , `String "installation reads the daily files and takes only limit and level" )
                     ; "params", `List (List.map (fun param -> `String param) params)
                     ])
                   reqd
               | [] ->
                 let logs_dir = Filename.concat (Workspace.masc_dir config) Common.logs_dirname in
                 (match
                    Systhread_host.run ~label:"dashboard-logs-installation" (fun () ->
                      Server_logs_query.read_installation_rows ~logs_dir
                        ~now:(Unix.gettimeofday ()) ~installation
                        ~limit:query.Server_logs_query.limit
                        ~min_level:query.Server_logs_query.min_level)
                  with
                  | Error message ->
                    Http.Response.json_value ~status:`Internal_server_error ~compress:true
                      ~request:req
                      (`Assoc
                        [ "error", `String "log_files_unreadable"
                        ; "message", `String message
                        ; "installation", `String installation
                        ])
                      reqd
                  | Ok { Server_logs_query.entries; unreadable_rows } ->
                    let ring_bounds = Log.Ring.bounds () in
                    let json =
                      Server_logs_query.to_json
                        ~installation:{ Server_dashboard_logs_json.installation; unreadable_rows }
                        ~config query ~ring_bounds entries
                    in
                    Http.Response.json_value ~compress:true ~request:req json reqd)))
       )
  (* surface/section open counters. Aggregate Otel_metric_store
     counters only; the request body is discarded after increment. *)
  |> Server_route.post Server_route.Read_auth "/api/v1/dashboard/nav-event" (fun _state req reqd ->
         Http.Request.read_body_async reqd (fun body_str ->
           let result =
             try
               let json = Yojson.Safe.from_string body_str in
               Dashboard_nav_event.parse_event_json json
             with Yojson.Json_error err ->
               Error ("invalid json: " ^ err)
           in
           match result with
           | Ok event ->
               Dashboard_nav_event.record event;
               respond_dashboard_ok ~request:req reqd
           | Error message ->
               Http.Response.json_value ~status:`Bad_request ~request:req
                 (`Assoc [ ("ok", `Bool false); ("error", `String message) ])
                 reqd)
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/config" (fun _state req reqd ->
         respond_cached_read ~request:req ~reqd ~cache_key:"config_introspect"
           ~ttl:config_cache_ttl_s
           (Pool_work.cpu ~name:__FUNCTION__ Env_config_introspect.to_json)
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/project-snapshot" (fun state req reqd ->
         let timing = Server_timing.create () in
         (* wait-free read via
            [Dashboard_snapshot.current ()].namespace_truth when the
            refresh fiber has populated it.  Cold start (or refresh
            spawned without ~state) falls through to the synchronous
            namespace-truth path inside the timing measurement. *)
         let json =
           Server_dashboard_snapshot_select.select_project_snapshot_json
             ~state ~sw ~clock ~timing req
         in
         Http.Response.json_value ~compress:true ~request:req ~extra_headers:(Server_timing.extra_header timing) json reqd
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/execution" (fun state req reqd ->
         (* The producer prepares all encodings once per snapshot. Requests
            select bytes and validate the identity ETag without recompression. *)
         let timing = Server_timing.create () in
         let context = execution_http_request ~state req in
         match Server_execution_task_view.of_query
             ~view:(Server_utils.query_param req "view")
             ~assignee:(Server_utils.query_param req "assignee") with
         | Some view ->
           let source = Server_timing.measure timing Server_timing.Cache_lookup (fun () ->
             dashboard_execution_task_source ~sw ~clock view context) in
           (match source with
            | Prepare_shared_view prepare ->
              let prepared = Server_timing.measure timing Server_timing.Cache_compute prepare in
              Server_cached_read_http.respond_prepared ~request:req reqd prepared
                ~extra_headers:(Server_timing.extra_header timing)
            | Project_per_request source ->
              Http.Response.json_value_from_cpu ~name:__FUNCTION__ ~compress:true ~request:req
                ~extra_headers:(Server_timing.extra_header timing)
                (fun () -> `OK, Server_execution_task_view.project view source) reqd)
         | None ->
         let response = dashboard_execution_wire_response ~sw ~clock ~timing context in
         (match response with
            | Execution_json json ->
              Http.Response.json_value_on_cpu ~compress:true ~request:req
                ~extra_headers:(Server_timing.extra_header timing) json reqd
            | Execution_payload payload ->
              let body, headers = Dashboard_cache.select_http_representation
                ~accept_encoding:(Httpun.Headers.get req.headers "accept-encoding") payload in
              Http.Response.json_lazy ~compress:false ~request:req ~etag:payload.etag
                ~extra_headers:(headers @ Server_timing.extra_header timing)
                (fun () -> body) reqd)
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/execution/publication" (fun state req reqd ->
         (* What a ready execution alert names: the last announced projection,
            served as sent. A read never computes the projection, so an alert
            and the read it causes cannot start another publication. *)
         match execution_publication_of_request (execution_http_request ~state req) with
         | Some payload ->
             let body, headers = Dashboard_cache.select_http_representation
               ~accept_encoding:(Httpun.Headers.get req.headers "accept-encoding") payload in
             Http.Response.json_lazy ~compress:false ~request:req ~etag:payload.etag
               ~extra_headers:headers (fun () -> body) reqd
         | None ->
             Http.Response.json_value ~status:`Not_found ~request:req
               (`Assoc [ "error", `String "no execution projection has been announced yet" ]) reqd)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/execution-trust" (fun state req reqd ->
         let prepared =
           dashboard_execution_trust_http_prepared ~state ~sw ~clock req
         in
         Server_cached_read_http.respond_prepared ~request:req reqd prepared
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/board" (fun state req reqd ->
         let config = Mcp_server.workspace_config state in
         Server_auth.with_board_access (fun reader actor ->
         Server_cached_read_http.respond ~request:req reqd
           (dashboard_memory_http_payload ~config ~reader ~actor req)
       ))
  |> Server_route.post (Server_route.Permission Masc_domain.CanReadState) "/api/v1/dashboard/link-previews" (fun state req reqd ->
           let max_bytes = 65_536 in
           Http.Request.read_body_async_with_limit reqd ~max_bytes
             ~on_body:(fun body_str ->
               handle_dashboard_link_previews state req reqd body_str)
             ~on_error:(function
               | Http.Request.Too_large limit ->
                 Http.Response.json_value ~status:`Payload_too_large ~request:req
                   (`Assoc [ "ok", `Bool false; "error", `String (Http.Request.too_large_body limit) ])
                   reqd
               | Http.Request.Internal exn ->
                 Http.Response.json_value ~status:`Internal_server_error ~request:req
                   (`Assoc [ "ok", `Bool false; "error", `String (Printexc.to_string exn) ])
                   reqd))
  |> Server_route.get (Server_route.Permission Masc_domain.CanReadState) "/api/v1/dashboard/link-preview-image"
       Server_routes_http_dashboard_handlers.handle_dashboard_link_preview_thumbnail
  |> Server_route.get (Server_route.Permission Masc_domain.CanReadState) "/api/v1/dashboard/workspace-memory-ledger" (fun state req reqd ->
           let base_path = (Mcp_server.workspace_config state).base_path in
           let cache_key =
             Server_dashboard_http_core_cache.workspace_memory_ledger_cache_key ~base_path
           in
           match
             Dashboard_cache.get_or_compute_payload
               ~preparation:Dashboard_cache.Http_encodings
               cache_key
               ~ttl:standard_cache_ttl_s
               (Pool_work.io ~name:__FUNCTION__ (fun () ->
                  match Workspace_memory_ledger_view.read ~base_path with
                  | Ok json -> json
                  | Error detail -> raise (Workspace_memory_ledger_unavailable detail)))
           with
           | payload -> Server_cached_read_http.respond ~request:req reqd payload
           | exception Workspace_memory_ledger_unavailable detail ->
             Http.Response.json_value ~status:`Service_unavailable ~request:req
               (`Assoc [ "error", `String detail ]) reqd)
  |> Server_route.get (Server_route.Permission Masc_domain.CanReadState) "/api/v1/dashboard/workspace-memory-inventory" (fun state req reqd ->
           let base_path = (Mcp_server.workspace_config state).base_path in
           match Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
             Workspace_memory_ledger.check_readable ~base_path) with
           | Error detail ->
             Http.Response.json_value ~status:`Service_unavailable ~request:req
               (`Assoc [ "error", `String detail ]) reqd
           | Ok () ->
             let cache_key =
               Server_dashboard_http_core_cache.workspace_memory_inventory_cache_key ~base_path in
             (match
                Dashboard_cache.get_or_compute_payload cache_key ~ttl:standard_cache_ttl_s
                  (Pool_work.io ~name:__FUNCTION__ (fun () ->
                     match Workspace_memory_ledger_view.inventory ~base_path () with
                     | Ok json -> json
                     | Error detail ->
                       raise (Workspace_memory_inventory_unavailable detail)))
              with
              | payload -> Server_cached_read_http.respond ~request:req reqd payload
              | exception Workspace_memory_inventory_unavailable detail ->
                Http.Response.json_value ~status:`Service_unavailable ~request:req
                  (`Assoc [ "error", `String detail ]) reqd))
  |> Server_route.get (Server_route.Permission Masc_domain.CanReadState) "/api/v1/dashboard/workspace-memory-context" (fun state req reqd ->
           let base_path = (Mcp_server.workspace_config state).base_path in
           let json = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
             Server_dashboard_http_keeper_memory_health.workspace_memory_context_http_json
               ~base_path) in
           Http.Response.json_value ~compress:true ~request:req json reqd)
  |> Server_route.get (Server_route.Permission Masc_domain.CanReadState) "/api/v1/dashboard/workspace-memory-curator" (fun state req reqd ->
           (* The curator owner's activity and last pass, read without waking
              it, so an operator can tell a pass at work from one that waits.
              [owner: null] means this server runs no owner for the workspace
              (no memory lanes here, setup unfinished, or shutting down). *)
           let base_path = (Mcp_server.workspace_config state).base_path in
           match Server_workspace_memory_curator.Status.read ~base_path with
           | Error detail ->
             Http.Response.json_value ~status:`Service_unavailable ~request:req
               (`Assoc [ "error", `String detail ]) reqd
           | Ok None -> Http.Response.json_value ~request:req (`Assoc [ "owner", `Null ]) reqd
           | Ok (Some status) ->
             Http.Response.json_value ~request:req
               (`Assoc [ "owner", Server_workspace_memory_curator.Status.to_json status ]) reqd)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/keeper-memory-health" (fun state req reqd ->
         let base_path = (Mcp_server.workspace_config state).base_path in
         (* [?keeper=] answers that Keeper's row alone, so a reader told that
            one Keeper's row moved reads that row instead of the fleet. *)
         match Option.map String.trim (Server_utils.query_param req "keeper") with
         | None ->
           respond_cached_read ~request:req ~reqd
             ~cache_key:(Server_dashboard_http_keeper_memory_health.fleet_cache_key ~base_path)
             ~ttl:standard_cache_ttl_s (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
               Server_dashboard_http_keeper_memory_health.keeper_memory_health_http_json
                 ~base_path))
         | Some "" ->
           respond_json_value_with_cors ~status:`Bad_request req reqd
             (`Assoc [ "error", `String "keeper is empty" ])
         | Some keeper ->
           Http.Response.json_value ~compress:true ~request:req
             (Pool_work.submit
                (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
                   Server_dashboard_http_keeper_memory_health.keeper_memory_health_row_http_json
                     ~base_path ~keeper)))
             reqd)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/task-loop" (fun state req reqd ->
         let config = Mcp_server.workspace_config state in
         match
           Server_dashboard_http_task_loop.window_of_query
             (Server_utils.query_param req Server_dashboard_http_task_loop.days_param)
         with
         | Error message ->
           respond_json_value_with_cors ~status:`Bad_request req reqd
             (`Assoc [ "error", `String message ])
         | Ok window ->
           respond_cached_read ~request:req ~reqd
             ~cache_key:
               (Server_dashboard_http_task_loop.cache_key ~base_path:config.base_path window)
             ~ttl:standard_cache_ttl_s
             (Pool_work.io ~name:__FUNCTION__ (fun () ->
                Server_dashboard_http_task_loop.http_json config window
                  ~now:(Unix.gettimeofday ()))))
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/runtime-observables" (fun _state req reqd ->
         let prepared =
           Server_dashboard_http_runtime_observables.runtime_observables_http_prepared ()
         in
         Server_cached_read_http.respond_prepared ~request:req reqd prepared
       )
  |> Server_routes_http_routes_keeper_gate.add_routes
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/schedule/prune" (fun state operator_name request reqd ->
           let config = Mcp_server.workspace_config state in
           match Server_dashboard_http_schedule_actions.prune_request_http_json
                   ~config ~operator_name ~target:request.Httpun.Request.target with
           | Ok json -> respond_json_value_with_cors request reqd json
           | Error message ->
             respond_json_value_with_cors ~status:`Bad_request request reqd
               (operator_error_json message)
         )

  |> Server_route.get (Server_route.Permission Masc_domain.CanAdmin) "/api/v1/operator" (fun state req reqd ->
         let json =
           match Server_auth_context.current () with
           | Some ctx ->
             operator_snapshot_for_actor_http_json
               ~state
               ~sw
               ~clock
               ~actor:(Server_auth_context.actor_of_principal ctx.caller.principal)
               req
           | None ->
             operator_snapshot_http_json
               ~state
               ~sw
               ~clock
               req
         in
         Http.Response.json_value ~compress:true ~request:req json reqd
       )
  |> Server_route.get (Server_route.Permission Masc_domain.CanAdmin) "/api/v1/operator/digest" (fun state req reqd ->
         let request = req in
         let result =
           match Server_auth_context.current () with
           | Some ctx ->
             operator_digest_for_actor_http_json
               ~state
               ~sw
               ~clock
               ~actor:(Server_auth_context.actor_of_principal ctx.caller.principal)
               req
           | None ->
             operator_digest_http_json ~state ~sw ~clock req
         in
         match result with
         | Ok json ->
             Http.Response.json_value ~compress:true ~request:req json reqd
         | Error message ->
             respond_json_value_with_cors ~status:`Bad_request request reqd (operator_error_json message)
       )
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_operator_action" }) "/api/v1/operator/action" (fun state authorized_actor req reqd ->
         let request = req in
         let auth_caller =
           Option.map (fun (ctx : Server_auth_context.caller_context) -> ctx.caller)
             (Server_auth_context.current ())
         in
         let legacy_keeper_caller = legacy_operator_keeper_caller () in
         Http.Request.read_body_async reqd (fun body_str ->
           try
             let args = Yojson.Safe.from_string body_str in
             let result =
               match auth_caller with
               | Some caller ->
                 operator_action_for_caller_http_json ~state ~sw ~clock ~caller ~args
               | None ->
                 operator_action_http_json
                   ~keeper_caller:legacy_keeper_caller ~state ~sw ~clock ~authorized_actor req ~args
             in
             match result with
             | Ok json ->
                 respond_json_value_with_cors request reqd json
             | Error message ->
                 respond_json_value_with_cors ~status:`Bad_request request reqd (operator_error_json message)
           with Yojson.Json_error msg ->
             respond_json_value_with_cors ~status:`Bad_request request reqd (operator_error_json (Printf.sprintf "invalid json: %s" msg))
         )
       )
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_operator_confirm" }) "/api/v1/operator/confirm" (fun state authorized_actor req reqd ->
         let request = req in
         let auth_caller =
           Option.map (fun (ctx : Server_auth_context.caller_context) -> ctx.caller)
             (Server_auth_context.current ())
         in
         let legacy_keeper_caller = legacy_operator_keeper_caller () in
         Http.Request.read_body_async reqd (fun body_str ->
           try
             let args = Yojson.Safe.from_string body_str in
             let result =
               match auth_caller with
               | Some caller ->
                 operator_confirm_for_caller_http_json ~state ~sw ~clock ~caller ~args
               | None ->
                 operator_confirm_http_json
                   ~keeper_caller:legacy_keeper_caller ~state ~sw ~clock ~authorized_actor req ~args
             in
             match result with
             | Ok json ->
                 respond_json_value_with_cors request reqd json
             | Error message ->
                 let status =
                   if
                     String.equal message "caller is not authorized for this Keeper"
                     || String.equal
                          message
                          (Auth_gate.reason_to_string Auth_gate.Pat_scope_lacks_own_keeper)
                   then `Forbidden
                   else `Bad_request
                 in
                 respond_json_value_with_cors ~status request reqd (operator_error_json message)
           with Yojson.Json_error msg ->
             respond_json_value_with_cors ~status:`Bad_request request reqd (operator_error_json (Printf.sprintf "invalid json: %s" msg))
         )
       )

  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/planning" (fun state req reqd ->
         let config = Mcp_server.workspace_config state in
         let payload = match Server_utils.query_param req "view" with
           | Some "work" -> cached_work_planning_payload ~config
           | _ -> cached_planning_payload ~config in
         Server_cached_read_http.respond ~request:req reqd payload
       )
  (* Cold-start bootstrap: routes to the shared SSOT
     [dashboard_bootstrap_http_json] in [Server_dashboard_http] so
     the HTTP/1.1 router and HTTP/2 gateway return identical
     payloads.  Slice list, error contract, and per-slice
     exception capture all live in the SSOT; this handler is
     just the auth + transport wrapper. *)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/bootstrap" (fun state req reqd ->
         let json = dashboard_bootstrap_http_json ~include_request_auth:false ~state ~sw ~clock req in
         Http.Response.json_value_on_cpu ~compress:true ~request:req json reqd
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/goals" (fun state req reqd ->
         let scope = Mcp_server.workspace_scope state in
         let config = scope.config in
         let cached, fresh = match Server_utils.query_param req "view" with
           | Some "pulse" -> cached_pulse_goals_payload, direct_pulse_goals_payload
           | Some "work" -> cached_work_goals_payload, direct_work_goals_payload
           | Some _ | None -> cached_goals_tree_payload, direct_goals_tree_payload in
         match Server_auth.validate_read_workspace_precondition ~config req with
         | Ok Server_auth.Workspace_read_unbound ->
           Server_cached_read_http.respond ~request:req reqd (cached ~config)
         | Ok Server_auth.Workspace_read_matched ->
           let accept_encoding = Http_response_payload.accept_encoding_fields
             (Httpun.Headers.get_multi req.headers "accept-encoding") in
           let json, body, encoding_headers = match fresh ~scope ~accept_encoding with
             | Ok (json, body, headers) -> json, body, headers
             | Error json ->
               let body, headers = Http_response_payload.compress_body ~accept_encoding (Yojson.Safe.to_string json) in
               json, body, headers in
           let status = Http.Response.timeout_envelope_status_override ~status:`OK json in
           let respond_changed_scope () =
             respond_goal_tree_workspace_refusal req reqd Workspace.Workspace_precondition_failed in
           let still_matched () = goal_tree_scope_current state scope &&
             match Server_auth.validate_read_workspace_precondition ~config req with
             | Ok Server_auth.Workspace_read_matched -> true
             | Ok Server_auth.Workspace_read_unbound | Error _ -> false in
           if still_matched () then
             Http.Response.bytes ~status
               ~headers:(encoding_headers @ ("cache-control", "private, no-store") ::
                 Server_utils.goal_tree_direct_read_header :: public_read_cors_headers req)
               ~content_type:"application/json; charset=utf-8" body reqd
           else respond_changed_scope ()
         | Error error ->
           respond_goal_tree_workspace_refusal req reqd error
       )
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/goals/candle" (fun state _actor req reqd ->
         let config = Mcp_server.workspace_config state in
         let status, json = Server_dashboard_goal_candle.response ~config req in
         let status = Http.Response.timeout_envelope_status_override ~status json in
         (* This live, credential-bound observation must not be converted to a
            conditional 304 by the general JSON responder. *)
         Http.Response.bytes ~status
           ~headers:(["cache-control", "private, no-store"] @ Server_dashboard_goal_candle.generation_headers @ public_read_cors_headers req)
           ~content_type:"application/json; charset=utf-8" (Yojson.Safe.to_string json) reqd
       )
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/goals/candle/hold/release" (fun state _actor req reqd ->
         Http.Request.read_body_async reqd (fun body ->
           let bad_request message =
             Error (`Bad_request, Keeper_api_types.error_json ~ok:false message) in
           let parse_hold_identity fields =
             let expected = List.filter (fun (key, _) -> String.equal key "expected_hold") fields in
             match expected with
             | [] -> Ok None
             | [_, `Assoc entries] when List.length entries = 2 ->
               (match List.assoc_opt "request_id" entries, List.assoc_opt "verification_run_id" entries with
                | Some (`String request_id), Some (`String verification_run_id)
                  when String.trim request_id <> "" && String.trim verification_run_id <> "" ->
                  Ok (Some ({request_id; verification_run_id} : Candle_hold_release.hold_identity))
                | _ -> bad_request "expected_hold must contain request_id and verification_run_id")
             | _ -> bad_request "invalid expected_hold precondition" in
           let answer =
             let open Result.Syntax in
             let* json = match Yojson.Safe.from_string body with
               | json -> Ok json
               | exception Yojson.Json_error detail -> bad_request ("invalid JSON: " ^ detail) in
             let* goal_id, hold = match json with
               | `Assoc fields ->
                 (match List.assoc_opt "goal_id" fields with
                  | Some (`String goal_id) when String.trim goal_id <> "" ->
                    let* hold = parse_hold_identity fields in
                    Ok (String.trim goal_id, hold)
                  | Some (`String _) -> bad_request "goal_id must not be blank"
                  | Some _ -> bad_request "goal_id must be a string"
                  | None -> bad_request "goal_id field is required")
               | _ -> bad_request "the body must be a JSON object" in
             let config = Mcp_server.workspace_config state in
             let* _workspace_matched =
               Workspace.validate_expected_workspace ~config json
               |> Result.map_error Server_refusal.expected_workspace_error in
             Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
               match Candle_hold_release.release ~now:(fun () -> Eio.Time.now clock) ~config
                       ~goal_id ~expected_hold:hold with
               | Ok outcome ->
                 (match outcome with
                  | Candle_hold_release.Released _ -> Candle_payout_worker.wake ()
                  | Candle_hold_release.Not_waiting _ | Candle_hold_release.Not_held _
                  | Candle_hold_release.Unknown_goal _ | Candle_hold_release.Superseded _ -> ());
                 Ok outcome
               | Error detail -> bad_request detail)
           in
           match answer with
           | Error (status, response) ->
             respond_json_value_with_cors ~status req reqd response
           | Ok (Candle_hold_release.Released { goal_id }) ->
             respond_json_value_with_cors req reqd
               (`Assoc ["ok", `Bool true; "outcome", `String "released"; "goal_id", `String goal_id])
           | Ok (Candle_hold_release.Not_waiting { goal_id }) ->
             respond_json_value_with_cors ~status:`Conflict req reqd
               (`Assoc ["ok", `Bool false; "outcome", `String "not_waiting"; "goal_id", `String goal_id])
           | Ok (Candle_hold_release.Not_held { goal_id }) ->
             respond_json_value_with_cors ~status:`Conflict req reqd
               (`Assoc ["ok", `Bool false; "outcome", `String "not_held"; "goal_id", `String goal_id])
           | Ok (Candle_hold_release.Unknown_goal { goal_id }) ->
             respond_json_value_with_cors ~status:`Bad_request req reqd
               (`Assoc ["ok", `Bool false; "outcome", `String "unknown_goal"; "goal_id", `String goal_id])
           | Ok (Candle_hold_release.Superseded { goal_id }) ->
             respond_json_value_with_cors ~status:`Conflict req reqd
               (`Assoc ["ok", `Bool false; "outcome", `String "superseded"; "goal_id", `String goal_id])))
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/goals/detail" (fun state req reqd ->
         let config = Mcp_server.workspace_config state in
         match Server_auth.validate_read_workspace_precondition ~config req with
         | Error error ->
           let body, status = Server_auth.read_workspace_precondition_error_response error in
           respond_json_value_with_cors ~status req reqd body
         | Ok (Server_auth.Workspace_read_unbound | Server_auth.Workspace_read_matched) ->
         let goal_id =
           Server_utils.query_param req "goal_id"
           |> Option.map String.trim
           |> Option.value ~default:""
         in
         if goal_id = "" then
           respond_public_read_json_value ~status:`Bad_request req reqd
             (Keeper_api_types.error_json ~ok:false "goal_id query param is required")
         else
           let cache_key = goal_detail_cache_key ~config ~goal_id in
           respond_cached_read ~request:req ~reqd ~cache_key ~ttl:standard_cache_ttl_s
             (Pool_work.cpu ~name:__FUNCTION__ (fun () -> dashboard_goal_detail_http_json ~config ~goal_id))
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/tasks/search-text" (fun state req reqd ->
         let config = Mcp_server.workspace_config state in
         let status, json = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
           Server_dashboard_task_search_text.read ~config)
           |> Server_dashboard_task_search_text.response in
         Http.Response.json_value ~status:(status :> Httpun.Status.t)
           ~compress:true ~request:req json reqd
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/tasks/detail" (fun state req reqd ->
         let task_id = Server_utils.query_param req "task_id" in
         let config = Mcp_server.workspace_config state in
         let status, json = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
           Server_dashboard_task_detail.read ~config ~task_id)
           |> Server_dashboard_task_detail.response in
         Http.Response.json_value ~status:(status :> Httpun.Status.t)
           ~compress:true ~request:req json reqd
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/tasks/inspection" (fun state req reqd ->
         let task_id=Server_utils.query_param req "task_id" in
         let config=Mcp_server.workspace_config state in
         let status,json=Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
           Server_dashboard_task_detail.inspect ~config ~task_id)
           |> Server_dashboard_task_detail.inspection_response in
         Http.Response.json_value ~status:(status :> Httpun.Status.t)
           ~compress:true ~request:req json reqd
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/tasks/history/page" (fun state req reqd ->
         Server_routes_http_dashboard_handlers.handle_dashboard_task_history_page state req reqd
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/tasks/history" (fun state req reqd ->
         handle_dashboard_task_history state req reqd
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/tools" (fun state req reqd ->
           let request = req in
           let keeper =
             Option.bind (Server_utils.query_param request "keeper") (fun raw ->
               let trimmed = String.trim raw in
               if String.equal trimmed "" then None else Some trimmed)
           in
           let run () =
             let timing = Server_timing.create () in
             (* wait-free read via
                [Dashboard_snapshot.current ()] for the global catalog. An exact
                Keeper selector computes the effective surface beside it. *)
             let response =
               Server_dashboard_snapshot_select.select_tools_response
                 ~timing
                 ?keeper
                 (Mcp_server.workspace_config state)
             in
             let extra_headers = public_read_cors_headers req @ Server_timing.extra_header timing in
             match response with
             | Server_dashboard_snapshot_select.Tools_json json ->
               Http.Response.json_value ~compress:true ~request:req
                 ~extra_headers json reqd
             | Tools_prepared tools ->
               let body, headers = Http_response_payload.select_prepared
                 ~accept_encoding:(Httpun.Headers.get req.headers "accept-encoding")
                 tools.encoded in
               Http.Response.json_lazy ~compress:false ~request:req ~etag:tools.etag
                 ~extra_headers:(headers @ extra_headers)
                 (fun () -> body) reqd
           in
           match keeper with
           | Some keeper ->
             Server_auth_gate_wrappers.with_keeper_access
               reqd
               ~scope:Server_auth_context.Sandbox_or_stop
               ~keeper
               run
           | None -> run ()
       )
  (* Schedule projection, served by its owner. The no-query aggregate keeps its
     shared live cache; an exact schedule_id lookup reads the same ledger and
     row encoder without adding a client-controlled cache key. *)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/scheduled-automation" (fun state req reqd ->
         match
           Server_dashboard_http.dashboard_scheduled_automation_query_http_response
             ~config:(Mcp_server.workspace_config state)
             req
         with
         | Server_dashboard_http.Scheduled_automation_payload payload ->
           Server_cached_read_http.respond ~request:req reqd payload
         | Server_dashboard_http.Scheduled_automation_json json ->
           Http.Response.json_value ~compress:true ~request:req json reqd
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/tool-quality" (fun state req reqd ->
         let n =
           let raw = match Server_utils.query_param req "n" with
             | Some s -> int_of_string_opt s |> Option.value ~default:5000
             | None -> 5000
           in
           max 1 (min 50000 raw)
         in
         let window_hours =
           match Server_utils.query_param req "window_hours" with
           | Some s ->
             (match float_of_string_opt s with
              | Some value when Float.is_finite value && value > 0.0 ->
                Some (Float.max 0.1 (Float.min 168.0 value))
              | Some _ | None -> None)
           | None -> None
         in
         let sampling = Dashboard_http_tool_quality.select_sampling ~n ?window_hours () in
         let sampling_key = match sampling with
           | Dashboard_http_tool_quality.Window_hours hours ->
             `List [`String "window_hours"; `String (Printf.sprintf "%h" hours)]
           | Dashboard_http_tool_quality.Recent_n count ->
             `List [`String "recent_n"; `Int count] in
         let cache_key =
           Server_dashboard_http_core_cache.dashboard_cache_key
             (Mcp_server.workspace_config state) "tool_quality"
             (Yojson.Safe.to_string sampling_key)
         in
         (* TTL extended 5s→30s — [aggregate] over a 24h window was
            measured at 30s cache miss (curl --max-time 30 timeout in the
            page→endpoint profile). The window itself is hours-scale so
            6× longer TTL still serves near-live data; under 30s window the
            poll just hit the previous compute and never wait 30s again. *)
         (* [Dashboard_cache.get_or_compute_payload] takes a
            [unit -> Yojson.Safe.t] compute and must not store a 503 for the
            TTL, so the typed read failure leaves the compute as an exception:
            the cache drops the computing slot and re-raises when it has
            nothing stale to serve, and the route answers 503 rather than a
            payload with zero calls (audit F397). *)
         let payload =
           match
             Dashboard_cache.get_or_compute_payload
               ~preparation:Dashboard_cache.Http_encodings
               cache_key ~ttl:config_cache_ttl_s
               (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
                  match Dashboard_http_tool_quality.aggregate sampling with
                  | Ok json -> json
                  | Error (Keeper_tool_call_log.Index_unavailable detail) ->
                    raise (Tool_quality_log_unavailable detail)))
           with
           | payload -> Ok payload
           | exception Tool_quality_log_unavailable detail -> Error detail
         in
         match payload with
         | Ok payload -> Server_cached_read_http.respond ~request:req reqd payload
         | Error detail ->
           Http.Response.json_value
             ~status:`Service_unavailable
             ~compress:true
             ~request:req
             (Server_refusal.json
                ~code:Server_refusal.Code.(Keeper_read Tool_call_store_unavailable)
                detail)
             reqd
       )
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/diagnostics/memprof" (fun _state _agent_name req reqd ->
            let json = Server_diagnostics_memprof.report_json () in
            Http.Response.json_value ~compress:true ~request:req json reqd)
  |> Server_diagnostics_memprof.register_counter_routes
  (* Operator diagnostic, never cached and never public: the walk stalls
     the process, so only an admin token may ask for it, and each call
     must walk afresh to say what the heap holds now. *)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/diagnostics/heap-roots" (fun _state _agent_name req reqd ->
            let json = Server_diagnostics_heap_roots.report_json () in
            Http.Response.json_value ~compress:true ~request:req json reqd)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/transport-health" (fun state req reqd ->
         (* No route cache here. The producer reads live Transport_metrics on
            every request and only reuses prepared bytes when the live metrics
            tree is unchanged within a short coalescing window (#27652). *)
         let prepared = dashboard_transport_health_http_prepared ~state in
         Server_cached_read_http.respond_prepared ~request:req reqd prepared
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/clients" (fun state req reqd ->
         (* Everyone attached to this workspace in one reading: directory
            agents, state-backed sessions, and runtime fibers, merged with
            each row's source by [Workspace.get_active_agent_sources_observed].
            The TUI's Runtime family reads this to answer "who is connected",
            which no other surface lists — the keeper roster carries keepers
            only, so a non-keeper MCP client is invisible there. Sorted by
            name so two readings a refresh apart diff as row changes, not
            reorderings. Observation-only: joining a session to its task
            binding is a read, and the backlog stays the authority on
            ownership. *)
         let config = Mcp_server.workspace_config state in
         let rows, read_failures =
           Workspace.get_active_agent_sources_observed config
         in
         let sorted =
           List.sort
             (fun ((a : Masc_domain.agent), _) ((b : Masc_domain.agent), _) ->
                String.compare a.name b.name)
             rows
         in
         let json =
           `Assoc
             [ ("schema", `String "masc.dashboard.clients.v2")
             ; ("generated_at", `String (Masc_domain.now_iso ()))
             ; ("observation_only", `Bool true)
             ; ( "clients"
               , `List
                   (List.map
                      Server_dashboard_http_core_entities.dashboard_client_json
                      sorted) )
               (* A source that could not be read leaves its rows out; the
                  reader is told so and reads again rather than taking the
                  shorter roster as the whole one. *)
             ; ("read_failures", `List (List.map (fun detail -> `String detail) read_failures))
             ]
         in
         Http.Response.json_value ~compress:true ~request:req json reqd
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/harness-health" (fun state req reqd ->
         let since = Server_utils.query_param req "since" in
         let until = Server_utils.query_param req "until" in
         let base_path = (Mcp_server.workspace_config state).base_path in
         let cache_key =
           Printf.sprintf "%s%s:%s:%s" Dashboard_harness_health.cache_key_prefix
             base_path
             (Option.value ~default:"-" since)
             (Option.value ~default:"-" until)
         in
         respond_cached_read ~request:req ~reqd ~cache_key ~ttl:standard_cache_ttl_s
           (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
              Dashboard_harness_health.json ?since ?until ~base_path ()))
       )
  (* An operator's own verdict on a harness row. The label is ground truth
     for judge calibration, so it takes the admin permission and the
     authenticated caller becomes the labeler — no anonymous ground truth. *)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/harness-label" (fun state agent_name req reqd ->
           Http.Request.read_body_async reqd (fun body_str ->
             match Dashboard_harness_health.parse_label_body body_str with
             | Error message ->
               Keeper_api_types.respond_error ~status:`Bad_request ~request:req reqd message
             | Ok label ->
               Dashboard_harness_health.record_operator_label
                 ~base_path:(Mcp_server.workspace_config state).base_path
                 ~labeler:agent_name label;
               Http.Response.json_value ~request:req
                 (`Assoc [ "ok", `Bool true ]) reqd))
  (* ── Telemetry unified view ── *)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/telemetry" handle_telemetry
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/telemetry/summary" (fun state req reqd ->
         let timing = Server_timing.create () in
         (* wait-free read via
            [Dashboard_snapshot.telemetry_prepared_for_config] when the
            refresh fiber has published; falls back through the same
            [Telemetry_unified.summary_json] path for cold start. *)
         let response =
           Server_dashboard_snapshot_select.select_telemetry_summary_response
             ~timing (Mcp_server.workspace_config state)
         in
         let extra_headers = Server_timing.extra_header timing in
         match response with
         | Server_dashboard_snapshot_select.Telemetry_json json ->
           Http.Response.json_value ~compress:true ~request:req ~extra_headers json reqd
         | Server_dashboard_snapshot_select.Telemetry_prepared prepared ->
           let body, headers =
             Http_response_payload.select_prepared
               ~accept_encoding:(Http_response_payload.accept_encoding_fields
                 (Httpun.Headers.get_multi req.headers "accept-encoding"))
               prepared.encoded
           in
           Http.Response.json_lazy ~compress:false ~request:req ~etag:prepared.etag
             ~extra_headers:(headers @ extra_headers) (fun () -> body) reqd
       )

  (* ── Dashboard delete actions (extracted) ── *)
  |> Server_dashboard_http_delete_actions.add_delete_action_routes

  (* ── Keeper routes (extracted) ── *)
  |> Server_routes_http_routes_keepers.add_routes ~sw ~clock

  (* ── Agent API routes (extracted) ── *)
  |> Server_dashboard_http_agent_api.add_agent_api_routes
