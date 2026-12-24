open Server_dashboard_runtime_declaration_projection

type dashboard_runtime_probe_cache_entry =
  { probe : Runtime_probe_view.probe
  ; refreshed_at : float
  }

let dashboard_runtime_probe_cache : dashboard_runtime_probe_cache_entry option Atomic.t =
  Atomic.make None
;;

let dashboard_runtime_probe_cache_ttl_sec = 30.0
let dashboard_runtime_probe_force_min_refresh_sec = 10.0
(* Metadata-probe timeout. The dashboard sends a GET to the provider's
   declared healthcheck or a protocol-specific metadata endpoint. It never
   sends a completion request, so there
   is no warm-KV inference to wait for. A dead/dropping runtime therefore fails
   fast (RST) and a slow one is bounded here. A 15s
   timeout let one unreachable runtime stall the whole dashboard for the
   full window ("runtime-probe 한 번 잡히면 모든 게 다 느려짐"); 5s is a ~10x margin
   over observed metadata latency (<500ms) while cutting the worst-case stall
   by 3x.

   Caveat: this 5s is a total-request cap that also bounds remote provider
   [/models] endpoints (Messages/Chat APIs reached over the public internet),
   not just loopback Ollama. A legitimately-slow-but-alive cloud endpoint that
   the prior 15s tolerated can now be cut to [network_error]/unreachable;
   because the probe runs off the hot path and the next probe retries this
   self-heals, but the <500ms margin is evidenced for the local path only. *)
let dashboard_runtime_probe_timeout_sec = 5
(* Concurrency cap for the parallel runtime-probe fan-out
   ([dashboard_runtime_probe_of_runtimes]). The configured runtime
   fleet is small (a handful of providers), so this is a safety bound against
   unbounded fork rather than a tuned throughput knob. *)
let dashboard_runtime_probe_max_fibers = 8

let dashboard_runtime_probe_runner_hook : (unit -> Runtime_probe_view.probe) option Atomic.t =
  Atomic.make None
;;

let dashboard_runtime_provider_http_get_hook :
  (url:string ->
   headers:(string * string) list ->
   timeout_sec:float ->
   (int * (string * string) list * string, string) result)
    option
    Atomic.t
  =
  Atomic.make None
;;

let set_dashboard_runtime_probe_runner_for_tests hook =
  Atomic.set dashboard_runtime_probe_runner_hook (Some hook)
;;

let clear_dashboard_runtime_probe_runner_for_tests () =
  Atomic.set dashboard_runtime_probe_runner_hook None
;;

let set_dashboard_runtime_provider_http_get_for_tests hook =
  Atomic.set dashboard_runtime_provider_http_get_hook (Some hook)
;;

let clear_dashboard_runtime_provider_http_get_for_tests () =
  Atomic.set dashboard_runtime_provider_http_get_hook None
;;

let clear_dashboard_runtime_probe_cache_for_tests () =
  Atomic.set dashboard_runtime_probe_cache None
;;

let set_dashboard_runtime_probe_cache_for_tests ~probe ~age_sec () =
  (* Seed the probe cache with a value [age_sec] seconds old so tests can drive
     the fresh / recent-window / stale branches of [dashboard_runtime_probe_http_json]
     deterministically. Unit tests have no Eio switch to fork a real background
     refresh into, so the cache must be seeded directly. The [age_sec] is
     translated to an absolute [refreshed_at] here so callers do not depend on
     [Time_compat]. *)
  Atomic.set
    dashboard_runtime_probe_cache
    (Some { probe; refreshed_at = Time_compat.now () -. age_sec })
;;


let dashboard_runtime_probe_timeout_sec_float =
  Float.of_int dashboard_runtime_probe_timeout_sec
;;

let dashboard_runtime_append_probe_path base ~suffix =
  let base = Host_address.trim_trailing_slashes (String.trim base) in
  if String.equal base "" || String.ends_with ~suffix base
  then base
  else base ^ suffix
;;

(* What the probe can do with an HTTP endpoint, decided by the wire format.
   An official-client format reached over HTTP is a misconfiguration. Vertex
   authenticates with Google Application Default Credentials that only the
   provider transport can mint, so its reachability is not probed here; that
   is a stated skip, not a broken transport (it used to answer with the
   codex-app-server message). *)
type dashboard_runtime_probe_target =
  | Probe_url of string
  | Probe_requires_cli_transport
  | Probe_native_auth

let dashboard_runtime_probe_target (provider : Runtime_schema.provider) base_url =
  match provider.api_format, provider.healthcheck with
  | ( Runtime_schema.Codex_app_server_runtime
  | Runtime_schema.Claude_code_runtime
  | Runtime_schema.Acp_runtime ), _ -> Probe_requires_cli_transport
  | Runtime_schema.Vertex_gemini_api, _ -> Probe_native_auth
  | ( Runtime_schema.Ollama_api | Runtime_schema.Messages_api
    | Runtime_schema.Gemini_api | Runtime_schema.Chat_completions_api ), Some healthcheck ->
    Probe_url (Runtime_schema.healthcheck_probe_url healthcheck ~endpoint:base_url)
  | Runtime_schema.Ollama_api, None ->
    let base = Host_address.trim_trailing_slashes (String.trim base_url) in
    Probe_url
      (if String.ends_with ~suffix:"/api/tags" base
       then base
       else if String.ends_with ~suffix:"/api" base
       then base ^ "/tags"
       else base ^ "/api/tags")
  | Runtime_schema.Messages_api, None ->
    let base = Uri.of_string (String.trim base_url) in
    Probe_url (Runtime_model_discovery.messages_model_list_uri base |> Uri.to_string)
  | (Runtime_schema.Gemini_api | Runtime_schema.Chat_completions_api), None ->
    Probe_url (dashboard_runtime_append_probe_path base_url ~suffix:"/models")
;;

let dashboard_runtime_url_for_json raw =
  let uri = Uri.of_string raw in
  Uri.with_uri ~userinfo:None ~query:None ~fragment:None uri |> Uri.to_string
;;

let dashboard_runtime_http_url_valid url =
  let uri = Uri.of_string url in
  match Option.map String.lowercase_ascii (Uri.scheme uri), Uri.host uri with
  | Some ("http" | "https"), Some host when String.trim host <> "" -> true
  | _ -> false
;;

let dashboard_runtime_probe_headers
    ~(provider_config : Llm_provider.Provider_config.t)
    (runtime : Runtime_instance.t)
  =
  Runtime_instance.validate_dispatch_credential ~provider_config runtime
  |> Result.map_error (function
    (* The member probe can report the credential kind. The configured name
       belongs to the admin accounts response. *)
    | Runtime_instance.Required_env_credential_missing { provider_id; env_key = _ } ->
      Printf.sprintf "provider %S has no configured environment credential" provider_id
    | ( Runtime_instance.Declared_credential_unavailable _
      | Runtime_instance.Undeclared_credential _
      | Runtime_instance.Missing_credential_selection _ ) as error ->
      Runtime_instance.dispatch_credential_error_to_string error)
  |> Result.map (fun () ->
    let auth_headers = Llm_provider.Provider_config.auth_headers_for_config provider_config in
    let base_headers = ["Accept", "application/json"] @ provider_config.headers in
    (auth_headers <> [], auth_headers @ base_headers))
;;

let dashboard_runtime_credential_required (runtime : Runtime_instance.t) =
  match runtime.execution with
  | Runtime_execution.Codex_app_server _
  | Runtime_execution.Claude_code _
  | Runtime_execution.Acp _ -> Option.is_some runtime.provider.credentials
  | Runtime_execution.Agent_core _ ->
    match runtime.credential_admission with
    | None -> false (* The admission check refuses this invalid runtime before HTTP. *)
    | Some selected ->
      match Runtime_credential_selection.requirement selected with
      | Not_required -> false
      | Unknown_provider -> false (* No selected requirement; existing runtime admission is preserved. *)
      | Required_undeclared | Required_env _ | Required_inline | Required_file -> true
;;

let dashboard_runtime_probe_transport_kind = function
  | Runtime_schema.Cli _ -> "cli"
  | Runtime_schema.Http url
    when Uri.of_string url |> Uri.host |> Host_address.is_loopback_host_opt ->
    "local"
  | Runtime_schema.Http _ -> "http"
;;

let dashboard_runtime_probe_http_get ~url ~headers ~timeout_sec =
  match Atomic.get dashboard_runtime_provider_http_get_hook with
  | Some hook -> hook ~url ~headers ~timeout_sec
  | None ->
    let clock = Eio_context.get_clock_opt () in
    (match Masc_http_client.get_response_sync ?clock ~timeout_sec ~url ~headers () with
     | Ok response -> Ok (response.status, response.headers, response.body)
     | Error _ as error -> error)
;;

let dashboard_runtime_header_value name headers =
  let name = String.lowercase_ascii name in
  headers
  |> List.find_map (fun (k, v) ->
    if String.equal name (String.lowercase_ascii k) then Some v else None)
;;

let dashboard_runtime_list_member_len key json =
  match Json_util.assoc_member_opt key json with
  | Some (`List items) -> Some (List.length items)
  | _ -> None
;;

(* A provider's whole model list is parsed for this one number, and a list of
   several hundred models takes 10-15 ms. *)
let dashboard_runtime_model_count_of_body ~(api_format : Runtime_schema.api_format) body =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ @@ fun () ->
  try
    let json = Yojson.Safe.from_string body in
    match api_format with
    | Runtime_schema.Codex_app_server_runtime
    | Runtime_schema.Claude_code_runtime
    | Runtime_schema.Acp_runtime
    | Runtime_schema.Vertex_gemini_api -> None
    | Runtime_schema.Ollama_api | Runtime_schema.Gemini_api -> dashboard_runtime_list_member_len "models" json
    | Runtime_schema.Messages_api | Runtime_schema.Chat_completions_api ->
      (match dashboard_runtime_list_member_len "data" json with
       | Some _ as value -> value
       | None -> dashboard_runtime_list_member_len "models" json)
  with
  | Yojson.Json_error _ -> None
;;

let dashboard_runtime_status_of_http_status code : Runtime_probe_view.provider_status =
  if code >= 200 && code < 300
  then Reachable
  else if code = 401 || code = 403
  then Auth_failed
  else if code = 404
  then Endpoint_not_found
  else if code >= 500
  then Server_error
  else Http_error
;;

let dashboard_runtime_provider_probe
    ?(http_get = dashboard_runtime_probe_http_get)
    (rt : Runtime_instance.t)
  =
  let runtime_kind = dashboard_runtime_probe_transport_kind rt.provider.transport in
  let auth_kind = runtime_auth_kind_of_credential rt.provider.credentials in
  let credential_required = dashboard_runtime_credential_required rt in
  let endpoint_url =
    match rt.provider.transport with
    | Runtime_schema.Http url -> Some (dashboard_runtime_url_for_json url)
    | Runtime_schema.Cli _ -> None
  in
  let make ?probe_url ?http_status ?latency_ms ?model_count ?content_type
      ?downloaded_bytes ?error ~auth_present ~status ()
    : Runtime_probe_view.provider
    =
    { runtime_id = rt.id
    ; provider_id = rt.provider.id
    ; provider_display_name = rt.provider.display_name
    ; model_id = rt.model.id
    ; model_api_name = rt.model.api_name
    ; protocol = rt.provider.protocol
    ; runtime_kind
    ; transport =
        (match rt.provider.transport with
         | Runtime_schema.Http _ -> Http
         | Runtime_schema.Cli _ -> Cli)
    ; auth_kind
    ; credential_required
    ; auth_present
    ; status
    ; http_status
    ; latency_ms
    ; model_count
    ; content_type
    ; downloaded_bytes
    ; endpoint_url
    ; probe_url
    ; error
    ; checked_at = Masc_domain.now_iso ()
    }
  in
  match rt.provider.transport with
  | Runtime_schema.Cli _ ->
    make
      ~auth_present:false
      ~status:Runtime_probe_view.Skipped_cli
      ~error:"CLI runtimes do not expose an HTTP reachability endpoint"
      ()
  | Runtime_schema.Http endpoint_url ->
    begin match
      rt.execution,
      dashboard_runtime_probe_target rt.provider endpoint_url
    with
     | ( Runtime_execution.Codex_app_server _
       | Runtime_execution.Claude_code _
       | Runtime_execution.Acp _ ), _
     | Runtime_execution.Agent_core _, Probe_requires_cli_transport ->
      make
        ~auth_present:false
        ~status:Runtime_probe_view.Invalid_execution_transport
        ~error:"official-client runtimes must use the CLI transport"
        ()
     | Runtime_execution.Agent_core _, Probe_native_auth ->
      make
        ~auth_present:false
        ~status:Runtime_probe_view.Skipped_native_auth
        ~error:
          "Vertex Gemini authenticates with Google Application Default Credentials; \
           this probe holds no such credential and does not test reachability"
        ()
     | Runtime_execution.Agent_core sealed, Probe_url probe_url ->
      let probe_url_json = dashboard_runtime_url_for_json probe_url in
      if not (dashboard_runtime_http_url_valid probe_url)
      then
        make
          ~probe_url:probe_url_json
          ~auth_present:false
          ~status:Runtime_probe_view.Invalid_endpoint
          ~error:"runtime endpoint is not an absolute http(s) URL"
          ()
      else (
      (* The probe sends the credential its operator
         declared, so it asks the seal first (plan D4); a refused probe sends
         nothing. *)
      match Runtime_account_access.authorize_api sealed with
      | Error refusal ->
        make
          ~probe_url:probe_url_json
          ~auth_present:false
          ~status:Runtime_probe_view.Refused
          ~error:(Runtime_account_access.refusal_to_string refusal)
          ()
      | Ok provider_config ->
      match
        dashboard_runtime_probe_headers ~provider_config rt
      with
      | Error error ->
        make
          ~probe_url:probe_url_json
          ~auth_present:false
          ~status:Runtime_probe_view.Missing_auth
          ~error
          ()
      | Ok (auth_present, headers) ->
        let started_at = Time_compat.now () in
        (match
           http_get ~url:probe_url ~headers
             ~timeout_sec:dashboard_runtime_probe_timeout_sec_float
         with
         | Ok (http_status, response_headers, body) ->
           let latency_ms = (Time_compat.now () -. started_at) *. 1000.0 in
           let status = dashboard_runtime_status_of_http_status http_status in
           let model_count =
             if status = Runtime_probe_view.Reachable
             then dashboard_runtime_model_count_of_body ~api_format:rt.provider.api_format body
             else None
           in
           make
             ~probe_url:probe_url_json
             ~http_status
             ~latency_ms
             ?model_count
             ?content_type:(dashboard_runtime_header_value "content-type" response_headers)
             ?downloaded_bytes:(Some (String.length body))
             ~auth_present
             ~status
             ()
         | Error error ->
           let latency_ms = (Time_compat.now () -. started_at) *. 1000.0 in
           make
             ~probe_url:probe_url_json
             ~latency_ms
             ~auth_present
             ~status:Runtime_probe_view.Network_error
             ~error
             ()))
    end
;;

let dashboard_runtime_probe_representatives runtimes =
  let _, representatives_rev =
    List.fold_left
      (fun (seen, representatives_rev) (runtime : Runtime_instance.t) ->
         if Set_util.StringSet.mem runtime.provider.id seen
         then seen, representatives_rev
         else
           ( Set_util.StringSet.add runtime.provider.id seen
           , runtime :: representatives_rev ))
      (Set_util.StringSet.empty, [])
      runtimes
  in
  List.rev representatives_rev
;;

let dashboard_runtime_project_provider_probe
      (runtime : Runtime_instance.t)
      (probe : Runtime_probe_view.provider)
  =
  { probe with
    runtime_id = runtime.id
  ; model_id = runtime.model.id
  ; model_api_name = runtime.model.api_name
  }
;;

let dashboard_runtime_probe_of_runtimes ?default_id runtimes : Runtime_probe_view.probe =
  (* Probe one representative per provider concurrently when a server switch
     is reachable (the
     production background-refresh fiber / boot warm, or a switch-bearing
     test). Models bound to one provider share its transport, credentials,
     protocol, and metadata endpoint, so repeating the same GET for every
     model creates duplicate load and duplicate-looking failures without new
     reachability evidence. The representative result is projected back onto
     every runtime row below so the public schema and exact runtime-id join stay
     unchanged.

     Each provider probe is an independent URL/HTTP connection with no
     shared mutable state, so the work is embarrassingly parallel and latency
     collapses from [sum latencies] to [max latencies] -- a dead runtime no
     longer serializes the probes after it.

     Concurrency goes through [Eio.Fiber.List.map]. It (a) preserves
     input order, so the count / summary / errors invariants below stay
     byte-identical to the sequential branch; (b) runs the bodies on its OWN
     internal switch and re-raises any non-[Cancelled] exception at THIS call
     site, NOT on the ambient (server root) switch. That distinction matters
     because the probe body is NOT total: [dashboard_runtime_provider_probe]
     reaches [Masc_http_client]'s pool init ([Pool.create] / [register_pool]),
     which can raise [Invalid_argument] / [Eio.Mutex.Poisoned]. A bare
     [Eio.Fiber.fork ~sw] onto the root switch would let such a raise call
     [Switch.fail sw] and cancel sibling server background fibers; routing
     through [Fiber.List.map] instead degrades the whole batch to the caller's
     failure envelope, which the probe loop caches -- the same outcome the
     sequential [List.map] already produces, so the parallel path is no worse than
     sequential under a rogue exn. [Eio.Cancel.Cancelled] (server shutdown)
     still propagates. Bounded at [dashboard_runtime_probe_max_fibers].

     Without a switch (unit tests, no Eio scheduler) it falls back to a
     sequential [List.map] so deterministic ordering and test seams hold. *)
  let representatives = dashboard_runtime_probe_representatives runtimes in
  let provider_probes =
    match Eio_context.get_switch_opt () with
    | None -> List.map dashboard_runtime_provider_probe representatives
    | Some _sw ->
      Eio.Fiber.List.map
        ~max_fibers:dashboard_runtime_probe_max_fibers
        dashboard_runtime_provider_probe
        representatives
  in
  let probes_by_provider =
    List.map2
      (fun (runtime : Runtime_instance.t) probe -> runtime.provider.id, probe)
      representatives
      provider_probes
  in
  let probes =
    List.map
      (fun (runtime : Runtime_instance.t) ->
         let probe = List.assoc runtime.provider.id probes_by_provider in
         dashboard_runtime_project_provider_probe runtime probe)
      runtimes
  in
  Runtime_probe_view.probe_of_providers
    ~source:runtime_inventory_source
    ~checked_at:(Masc_domain.now_iso ())
    ~default_runtime_id:default_id
    probes
;;

let dashboard_runtime_probe_payload_json_of_runtimes ?default_id runtimes =
  Runtime_probe_view.probe_to_json (dashboard_runtime_probe_of_runtimes ?default_id runtimes)
;;

let run_dashboard_runtime_probe () =
  match Atomic.get dashboard_runtime_probe_runner_hook with
  | Some hook -> hook ()
  | None ->
    let runtimes = Runtime.get_runtimes () in
    let default_id =
      Runtime.get_default_runtime () |> Option.map (fun (rt : Runtime_instance.t) -> rt.id)
    in
    dashboard_runtime_probe_of_runtimes ?default_id runtimes
;;

let dashboard_runtime_probe_degraded_envelope
      ~status ~error ~observation ~limitation () =
  (* Degraded probe shared by the warming-up (cold start, no prior cache value)
     and unreachable paths. Keeps [probe_ok] false and every summary count
     zero so the dashboard surfaces a clear "no data yet" state rather than
     stalling the HTTP response. *)
  Runtime_probe_view.degraded_probe
    ~source:runtime_inventory_source
    ~checked_at:(Masc_domain.now_iso ())
    ~status
    ~error
    ~observation
    ~limitation
;;

let dashboard_runtime_probe_failure_envelope_of_exn (exn : exn) =
  (* Kept as the probe value when a probe raises, so the dashboard surfaces the
     cause instead of the last good value (failure-visibility contract).
     [Printexc.to_string] carries the exception message into the [errors]
     array. Pure function so the envelope shape is unit-testable independent
     of the cache. *)
  dashboard_runtime_probe_degraded_envelope
    ~status:Runtime_probe_view.Unreachable
    ~error:(Printexc.to_string exn)
    ~observation:
      "The runtime probe failed; the value below is that failure, kept until \
       the server's next probe replaces it."
    ~limitation:"Failure envelope; a successful probe replaces it."
    ()
;;

let dashboard_runtime_probe_cached_value () =
  match Atomic.get dashboard_runtime_probe_cache with
  | Some entry -> Some (entry.probe, entry.refreshed_at)
  | None -> None
;;

let dashboard_runtime_probe_fresh_value ~now =
  match dashboard_runtime_probe_cached_value () with
  | Some (probe, refreshed_at)
    when now -. refreshed_at <= dashboard_runtime_probe_cache_ttl_sec ->
    Some (probe, refreshed_at)
  | _ -> None
;;

let dashboard_runtime_probe_recent_value ~now =
  match dashboard_runtime_probe_cached_value () with
  | Some (probe, refreshed_at)
    when now -. refreshed_at <= dashboard_runtime_probe_force_min_refresh_sec ->
    Some (probe, refreshed_at)
  | _ -> None
;;

(* The server probes the runtimes on its own clock: every
   [dashboard_runtime_probe_cache_ttl_sec], and at once when a forced read past
   the recent window asks for it. No read runs a probe. A probe someone asked
   for is announced as [runtime_probe] when it lands; a periodic one when what
   it found differs from the last probe, the times it was checked aside
   (operator decision 2026-11-04). *)
let dashboard_runtime_probe_requested = Atomic.make false
let dashboard_runtime_probe_request = Eio.Condition.create ()

(* Safe from any domain: [Eio.Condition.broadcast] is. *)
let request_dashboard_runtime_probe () =
  Atomic.set dashboard_runtime_probe_requested true;
  Eio.Condition.broadcast dashboard_runtime_probe_request
;;

(* A probe that raises caches the failure envelope, so readers see the cause
   rather than the last good value; the next probe replaces it. *)
let probe_dashboard_runtimes () =
  let probe =
    match run_dashboard_runtime_probe () with
    | fresh -> fresh
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn ->
      Log.Dashboard.warn "runtime probe failed: %s" (Printexc.to_string exn);
      dashboard_runtime_probe_failure_envelope_of_exn exn
  in
  Atomic.set dashboard_runtime_probe_cache (Some { probe; refreshed_at = Time_compat.now () })
;;

let dashboard_runtime_probe_moved ~previous ~current =
  match previous with
  | None -> true
  | Some previous -> not (Runtime_probe_view.equal_ignoring_check_times previous current)
;;

let start_dashboard_runtime_probe_loop ~sw ~clock =
  let await_request () =
    Eio.Condition.loop_no_mutex dashboard_runtime_probe_request (fun () ->
      if Atomic.exchange dashboard_runtime_probe_requested false then Some () else None)
  in
  let rec probe ~requested =
    let previous = Option.map fst (dashboard_runtime_probe_cached_value ()) in
    probe_dashboard_runtimes ();
    (match dashboard_runtime_probe_cached_value () with
     | Some (current, _) when requested || dashboard_runtime_probe_moved ~previous ~current ->
       Workspace_dataset_event.announce Workspace_dataset_event.Runtime_probe
     | Some _ | None -> ());
    let requested =
      Eio.Fiber.first
        (fun () ->
           Eio.Time.sleep clock dashboard_runtime_probe_cache_ttl_sec;
           false)
        (fun () ->
           await_request ();
           true)
    in
    probe ~requested
  in
  Eio.Fiber.fork ~sw (fun () -> Pool_lane.with_background (fun () -> probe ~requested:false))
;;

(* Tells a reader how the value it got stands against the probe loop, so a
   force=1 caller (the dashboard "Live probe" button) can tell "this is the
   value" from "a probe is on its way; [runtime_probe] announces it". *)
let dashboard_runtime_probe_view ?(force = false) () : Runtime_probe_view.envelope =
  let now = Time_compat.now () in
  let probe, cache_hit, refreshed_at, refresh_state =
    match
      if force
      then dashboard_runtime_probe_recent_value ~now
      else dashboard_runtime_probe_fresh_value ~now
    with
    | Some (cached, cached_at) ->
      ( cached
      , true
      , cached_at
      , if force then Runtime_probe_view.Refresh_recent else Runtime_probe_view.Refresh_fresh )
    | None ->
      if force then request_dashboard_runtime_probe ();
      (match dashboard_runtime_probe_cached_value () with
       | Some (stale, stale_at) ->
         stale, false, stale_at, Runtime_probe_view.Refresh_served_stale
       | None ->
         ( dashboard_runtime_probe_degraded_envelope
             ~status:Runtime_probe_view.Warming_up
             ~error:"background probe in progress"
             ~observation:
               "The server's first runtime probe since it started has not \
                finished; runtime_probe is announced when it does."
             ~limitation:
               "No probe value exists before the first probe finishes."
             ()
         , false
         , 0.0
         , Runtime_probe_view.Refresh_warming_up ))
  in
  let response_now = Time_compat.now () in
  { generated_at = Masc_domain.now_iso ()
  ; refreshed_at_unix = (if refreshed_at > 0.0 then Some refreshed_at else None)
  ; cache_ttl_sec = dashboard_runtime_probe_cache_ttl_sec
  ; cache_age_sec =
      (if refreshed_at > 0.0 then Some (max 0.0 (response_now -. refreshed_at)) else None)
  ; cache_hit
  ; refresh_state
  ; probe
  }
;;

let dashboard_runtime_probe_http_json ?force () =
  Runtime_probe_view.to_json (dashboard_runtime_probe_view ?force ())
;;

let runtime_endpoint_url_of_transport = function
  | Runtime_schema.Http url -> Some url
  | Runtime_schema.Cli _ -> None
;;

let runtime_http_transport_is_loopback url =
  Uri.of_string url |> Uri.host |> Host_address.is_loopback_host_opt
;;

(* Closed over the transports a runtime can have. The dashboard label is
   matched on the constructor, so a fourth transport kind needs its own arm
   instead of joining "cloud" in silence. Both mappings are exhaustive. *)
type runtime_transport_kind =
  | Kind_cli
  | Kind_local
  | Kind_http

let runtime_kind_of_transport = function
  | Runtime_schema.Cli _ -> Kind_cli
  | Runtime_schema.Http url when runtime_http_transport_is_loopback url -> Kind_local
  | Runtime_schema.Http _ -> Kind_http
;;

let runtime_kind_to_string = function
  | Kind_cli -> "cli"
  | Kind_local -> "local"
  | Kind_http -> "http"
;;

(* The operator-facing bucket: a non-loopback HTTP endpoint is remote. *)
let runtime_dashboard_kind_of_runtime_kind = function
  | Kind_local -> "local"
  | Kind_cli -> "cli"
  | Kind_http -> "cloud"
;;

let runtime_default_runtime_id () =
  Runtime.get_default_runtime () |> Option.map (fun (rt : Runtime_instance.t) -> rt.id)
;;

let effective_capabilities_json (rt : Runtime_instance.t) =
  let effective_input = Runtime_agent.input_capabilities_of_runtime rt in
  let supports_image_output = Runtime_agent.runtime_supports_image_output ~runtime:rt in
  let official_capability_fields () =
    [ "supports_tools", `Bool (Runtime_tool_support.declares_tools rt)
    ; "supports_native_streaming", `Bool rt.model.streaming
    ; "supports_multimodal_inputs", `Bool effective_input.supports_multimodal_inputs
    ; "supports_image_input", `Bool effective_input.supports_image_input
    ; "supports_image_output", `Bool supports_image_output
    ; "supports_document_input", `Bool effective_input.supports_document_input
    ; "supports_audio_input", `Bool effective_input.supports_audio_input
    ; "supports_video_input", `Bool effective_input.supports_video_input
    ]
  in
  match rt.execution with
  | Runtime_execution.Codex_app_server _ ->
    `Assoc
      ([ "source", `String "unverified"
       ; "execution", `String "codex_app_server"
       ; "verified", `Bool false
       ]
       @ official_capability_fields ())
  | Runtime_execution.Claude_code _ ->
    `Assoc
      ([ "source", `String "unverified"
       ; "execution", `String "claude_code"
       ; "execution_mode", `String "masc_mcp_only"
       ; "verified", `Bool false
       ]
       @ official_capability_fields ())
  | Runtime_execution.Acp config ->
    `Assoc
      ([ "source", `String "unverified"
       ; "execution", `String ("acp_" ^ Runtime_acp_client.driver_to_string config.driver)
       ; "driver", `String (Runtime_acp_client.driver_to_string config.driver)
       ; "verified", `Bool false
       ]
       @ official_capability_fields ())
  | Runtime_execution.Agent_core sealed ->
   (match
      Llm_provider.Provider_config.capabilities_for_config_model
        (Runtime_account_access.api_declaration sealed)
    with
  | None -> `Null
  | Some caps ->
    let accepted_reasoning_efforts =
      match caps.accepted_reasoning_efforts with
      | None -> `Null
      | Some efforts ->
        efforts
        |> List.map Llm_provider.Reasoning_effort.to_string
        |> Json_util.json_string_list
    in
    let supported_models =
      match caps.supported_models with
      | None -> `Null
      | Some models -> Json_util.json_string_list models
    in
    `Assoc
      [ "source", `String "agent_core-provider-config-model"
      ; "max_context_tokens", Json_util.int_opt_to_json caps.max_context_tokens
      ; "max_output_tokens", Json_util.int_opt_to_json caps.max_output_tokens
      ; "supports_tools", `Bool caps.supports_tools
      ; "supports_tool_choice", `Bool caps.supports_tool_choice
      ; "supports_required_tool_choice", `Bool caps.supports_required_tool_choice
      ; "supports_named_tool_choice", `Bool caps.supports_named_tool_choice
      ; "supports_parallel_tool_calls", `Bool caps.supports_parallel_tool_calls
      ; ( "assistant_tool_content_format"
        , `String (assistant_tool_content_format_wire caps.assistant_tool_content_format) )
      ; "supports_reasoning", `Bool caps.supports_reasoning
      ; "accepted_reasoning_efforts", accepted_reasoning_efforts
      ; "thinking_control_format", `String (thinking_control_format_wire caps.thinking_control_format)
      ; ( "preserve_thinking_control_format"
        , `String (preserve_thinking_control_format_wire caps.preserve_thinking_control_format)
        )
      ; "reasoning_output_format", `String (reasoning_output_format_wire caps.reasoning_output_format)
      ; "reasoning_streaming_format", reasoning_streaming_format_json caps.reasoning_streaming_format
      ; "reasoning_replay_override", `String (reasoning_replay_override_wire caps.reasoning_replay_override)
      ; "supports_response_format_json", `Bool caps.supports_response_format_json
      ; "supports_structured_output", `Bool caps.supports_structured_output
      ; "supports_multimodal_inputs", `Bool effective_input.supports_multimodal_inputs
      ; "supports_image_input", `Bool effective_input.supports_image_input
      ; "supports_image_output", `Bool supports_image_output
      ; "supports_document_input", `Bool caps.supports_document_input
      ; "supports_audio_input", `Bool caps.supports_audio_input
      ; "supports_video_input", `Bool caps.supports_video_input
      ; "modality_priority", `String (modality_priority_wire caps.modality_priority)
      ; "task", task_json caps.task
      ; "supports_native_streaming", `Bool caps.supports_native_streaming
      ; "supports_system_prompt", `Bool caps.supports_system_prompt
      ; "supports_assistant_prefill", `Bool caps.supports_assistant_prefill
      ; "supports_prompt_caching", `Bool caps.supports_prompt_caching
      ; "supports_top_k", `Bool caps.supports_top_k
      ; "supports_min_p", `Bool caps.supports_min_p
      ; "supports_seed", `Bool caps.supports_seed
      ; ( "ignored_sampling_parameters"
        , caps.ignored_sampling_parameters
          |> List.map Llm_provider.Capabilities.sampling_parameter_to_string
          |> Json_util.json_string_list )
      ; "emits_usage_tokens", `Bool caps.emits_usage_tokens
      ; "supported_models", supported_models
      ])
;;

let runtime_parameter_policy_json (rt : Runtime_instance.t) =
  let module RD = Llm_provider.Reasoning_dialect in
  let sampling_parameter_json_list values =
    values
    |> List.map Llm_provider.Capabilities.sampling_parameter_to_string
    |> Json_util.json_string_list
  in
  match rt.execution with
  | Runtime_execution.Codex_app_server _ ->
    `Assoc
      [ "source", `String "official-client-owned"
      ; "execution", `String "codex_app_server"
      ]
  | Runtime_execution.Claude_code _ ->
    `Assoc
      [ "source", `String "official-client-owned"
      ; "execution", `String "claude_code"
      ; "execution_mode", `String "masc_mcp_only"
      ]
  | Runtime_execution.Acp config ->
    `Assoc
      [ "source", `String "official-client-owned"
      ; "execution", `String ("acp_" ^ Runtime_acp_client.driver_to_string config.driver)
      ; "driver", `String (Runtime_acp_client.driver_to_string config.driver)
      ]
  | Runtime_execution.Agent_core sealed ->
    let provider_config = Runtime_account_access.api_declaration sealed in
    let dialect = RD.for_provider_config provider_config in
    let sampling_candidates = RD.sampling_params_ignored_when_thinking dialect in
    let ignored_sampling_params =
      List.filter
        (fun field -> RD.ignores_sampling_param dialect ~enable_thinking:None field)
        sampling_candidates
    in
    let always_ignored_sampling_params =
      List.filter
        (fun field -> RD.ignores_sampling_param dialect ~enable_thinking:(Some false) field)
        sampling_candidates
    in
    `Assoc
    [ "reasoning_toggle_wire", `String (RD.toggle_wire_to_string dialect.toggle_wire)
    ; "reasoning_replay_policy", `String (RD.replay_policy_to_string dialect.replay_policy)
    ; "ignored_sampling_params", sampling_parameter_json_list ignored_sampling_params
    ; ( "always_ignored_sampling_params"
      , sampling_parameter_json_list always_ignored_sampling_params )
    ]
;;

let admission_json (admission : Runtime_admission.t) =
  `Assoc
    [ "scope", `String (Runtime_admission.scope_to_wire admission.scope)
    ; "declared_max", Json_util.int_opt_to_json admission.declared_max
    ; "enforced_for_runtime", `Bool admission.enforced_for_runtime
    ; ( "snapshot"
      , match admission.slots with
        | None -> `Null
        | Some slots ->
          `Assoc
            [ "max_slots", `Int slots.max_slots
            ; "active", `Int slots.active
            ; "available", `Int slots.available
            ; "queue_length", `Int slots.queue_length
            ] )
    ]
;;

let runtime_inventory_entry_json ~default_id (rt : Runtime_instance.t) =
  let runtime_kind = runtime_kind_of_transport rt.provider.transport in
  let is_official_client_runtime =
    match Runtime_execution.checkpoint_owner rt.execution with
    | Runtime_execution.Official_client -> true
    | Runtime_execution.Masc_agent_core -> false
  in
  let runtime_status =
    if is_official_client_runtime then "configured_unverified" else "configured"
  in
  let effective_input = Runtime_agent.input_capabilities_of_runtime rt in
  let models = [ rt.model.api_name ] in
  let capabilities_declared, caps =
    match rt.model.capabilities with
    | Some caps -> true, caps
    | None ->
      ( false
      , Runtime_schema.model_capabilities_default
        (* DET-OK: absent [models.<id>.capabilities] is exposed below as
           [capabilities_declared=false]; the all-[None] record only keeps this
           read-only dashboard projection total, it is not a policy default. *) )
  in
  `Assoc
    [ "provider", `String rt.id
    ; "runtime_id", `String rt.id
    ; "provider_id", `String rt.provider.id
    ; "provider_display_name", `String rt.provider.display_name
    ; "model_id", `String rt.model.id
    ; "model_api_name", `String rt.model.api_name
    ; "protocol", `String rt.provider.protocol
    ; "usage_read_configured", `Bool (Option.is_some rt.provider.usage_read)
    ; "transport", `String (runtime_transport_string rt.provider.transport)
    ; "kind", `String (runtime_dashboard_kind_of_runtime_kind runtime_kind)
    ; "runtime_kind", `String (runtime_kind_to_string runtime_kind)
    ; "auth_kind", `String (runtime_auth_kind_of_credential rt.provider.credentials)
    ; "status", `String runtime_status
    ; "available", `Bool (not is_official_client_runtime)
    ; "is_default_runtime", `Bool (Option.equal String.equal default_id (Some rt.id))
    ; "max_context", `Int (Runtime_instance.max_context_of_runtime rt)
    ; "tools_support", `Bool (Runtime_tool_support.declares_tools rt)
    ; "thinking_support", Json_util.bool_opt_to_json rt.model.thinking_support
    ; "streaming", `Bool rt.model.streaming
      (* Per-model sampling temperature override ([models.<id>].temperature).
         [`Null] when unset (the runtime keeps the fleet fallback). Read-only
         projection for the dashboard runtime capability card. *)
    ; ( "temperature"
      , match rt.model.temperature with
        | Some t -> `Float t
        | None -> `Null )
    ; "top_p", Json_util.float_opt_to_json rt.model.top_p
    ; "top_k", Json_util.int_opt_to_json rt.model.top_k
    ; "min_p", Json_util.float_opt_to_json rt.model.min_p
      (* Additive capability projection for dashboard runtime snapshot cards.
         [supports_image_input] and [supports_multimodal_inputs] are
         single-sourced from [Runtime_agent.input_capabilities_of_runtime] so
         [effective_capabilities], [runtime_inventory_entry], and
         [runtime_resolved] agree across HTTP, CLI, and ACP runtimes. Raw
         runtime.toml declarations remain in [declared_spec.model.capabilities]. *)
    ; "capabilities_declared", `Bool capabilities_declared
    ; "max_output_tokens", Json_util.int_opt_to_json caps.max_output_tokens
    ; "supports_tool_choice", Json_util.bool_opt_to_json caps.supports_tool_choice
    ; "supports_required_tool_choice", Json_util.bool_opt_to_json caps.supports_required_tool_choice
    ; "supports_named_tool_choice", Json_util.bool_opt_to_json caps.supports_named_tool_choice
    ; "supports_parallel_tool_calls", Json_util.bool_opt_to_json caps.supports_parallel_tool_calls
    ; "supports_multimodal_inputs", `Bool effective_input.supports_multimodal_inputs
    ; "supports_image_input", `Bool effective_input.supports_image_input
    ; "supports_image_output", `Bool (Runtime_agent.runtime_supports_image_output ~runtime:rt)
      ; "supports_document_input", Json_util.bool_opt_to_json caps.supports_document_input
    ; "supports_audio_input", Json_util.bool_opt_to_json caps.supports_audio_input
    ; "supports_video_input", Json_util.bool_opt_to_json caps.supports_video_input
    ; "thinking_control_format", `String (thinking_control_format_wire caps.thinking_control_format)
    ; "anthropic_thinking_control", anthropic_thinking_control_json caps.anthropic_thinking_control
    ; "supports_response_format_json", Json_util.bool_opt_to_json caps.supports_response_format_json
    ; "supports_structured_output", Json_util.bool_opt_to_json caps.supports_structured_output
    ; "supports_system_prompt", Json_util.bool_opt_to_json caps.supports_system_prompt
    ; "supports_assistant_prefill", Json_util.bool_opt_to_json caps.supports_assistant_prefill
    ; "supports_prompt_caching", Json_util.bool_opt_to_json caps.supports_prompt_caching
    ; "supports_top_k", Json_util.bool_opt_to_json caps.supports_top_k
    ; "supports_min_p", Json_util.bool_opt_to_json caps.supports_min_p
    ; "supports_seed", Json_util.bool_opt_to_json caps.supports_seed
    ; "emits_usage_tokens", Json_util.bool_opt_to_json caps.emits_usage_tokens
    ; "effective_capabilities", effective_capabilities_json rt
    ; "parameter_policy", runtime_parameter_policy_json rt
    ; "request_config", runtime_request_config_json rt
    ; ( "provider_admission"
      , Option.fold ~none:`Null ~some:admission_json (Runtime_admission.of_runtime rt) )
    ; ( "verification"
      , if is_official_client_runtime
        then
          `Assoc
            [ "status", `String "unverified"
            ; "measured", `Bool false
            ; "evidence", `Null
            ; "reason", `String "no_successful_runtime_observation"
            ]
        else `Null )
    ; "declared_spec", runtime_declared_spec_json rt
    ; "model_count", `Int (List.length models)
    ; "models", Json_util.json_string_list models
    ; "source", `String runtime_inventory_source
    ; "endpoint_url", Json_util.string_opt_to_json (runtime_endpoint_url_of_transport rt.provider.transport)
    ; "note", `Null
    ]
;;

let runtime_unique_count values =
  values |> List.sort_uniq String.compare |> List.length
;;

let runtime_assignment_status_json ~default_id =
  let assignments =
    Runtime.keeper_assignments ()
    |> List.sort (fun (left, _) (right, _) -> String.compare left right)
  in
  let assignment_count = List.length assignments in
  let assigned_runtime_ids = List.map snd assignments in
  let assigned_runtimes = List.sort_uniq String.compare assigned_runtime_ids in
  let assigned_runtime_count = List.length assigned_runtimes in
  let default_assignment_count =
    match default_id with
    | None -> 0
    | Some default_id ->
      assignments
      |> List.filter (fun (_, runtime_id) -> String.equal runtime_id default_id)
      |> List.length
  in
  let single_runtime_pin = assignment_count > 1 && assigned_runtime_count = 1 in
  let assignments_match_default =
    assignment_count > 0 && default_assignment_count = assignment_count
  in
  let add_if condition warning warnings =
    if condition then warning :: warnings else warnings
  in
  let warnings =
    []
    |> add_if (assignment_count > 0) "explicit_assignments_present"
    |> add_if single_runtime_pin "single_runtime_assignment_pin"
    |> add_if assignments_match_default "assignments_match_default_runtime"
    |> List.rev
  in
  let status_wire, is_degraded =
    if warnings = []
    then "ok", false
    else if single_runtime_pin || assignments_match_default
    then "degraded", true
    else "watch", false
  in
  let blast_radius =
    if assignment_count = 0
    then "default_runtime_only"
    else if single_runtime_pin
    then "single_runtime_assignment_pin"
    else "mixed_runtime_assignments"
  in
  `Assoc
    [ "schema", `String "masc.runtime_assignment_status.v1"
    ; "source", `String runtime_inventory_source
    ; "status", `String status_wire
    ; "degraded", `Bool is_degraded
    ; "operator_action_required", `Bool (warnings <> [])
    ; "blast_radius", `String blast_radius
    ; "assignment_count", `Int assignment_count
    ; "assigned_runtime_count", `Int assigned_runtime_count
    ; "default_assignment_count", `Int default_assignment_count
    ; "default_runtime_id", Json_util.string_opt_to_json default_id
    ; "warnings", Json_util.json_string_list warnings
    ; "assigned_runtimes", Json_util.json_string_list assigned_runtimes
    ; ( "assignments"
      , `List
          (List.map
             (fun (keeper_name, runtime_id) ->
                `Assoc
                  [ "keeper", `String keeper_name
                  ; "runtime_id", `String runtime_id
                  ; ( "matches_default"
                    , `Bool (Option.equal String.equal default_id (Some runtime_id)) )
                  ])
             assignments) )
    ]
;;

let runtime_inventory_json () =
  let runtimes = Runtime.get_runtimes () in
  let default_id = runtime_default_runtime_id () in
  let kind_of_runtime (rt : Runtime_instance.t) =
    runtime_kind_of_transport rt.provider.transport
    |> runtime_dashboard_kind_of_runtime_kind
  in
  let count_models kind =
    runtimes
    |> List.filter (fun rt -> String.equal (kind_of_runtime rt) kind)
    |> List.length
  in
  let provider_ids = List.map (fun (rt : Runtime_instance.t) -> rt.provider.id) runtimes in
  `Assoc
    [ "updated_at", `String (Masc_domain.now_iso ())
    ; "source", `String runtime_inventory_source
    ; "config_path", Json_util.string_opt_to_json (Runtime.config_path ())
    ; "startup_degradation", Runtime.startup_report_to_yojson ()
    ; ( "summary"
      , `Assoc
          [ "providers", `Int (runtime_unique_count provider_ids)
          ; "runtimes", `Int (List.length runtimes)
          ; "local_models", `Int (count_models "local")
          ; "cloud_models", `Int (count_models "cloud")
          ; "cli_models", `Int (count_models "cli")
          ; "default_runtime_id", Json_util.string_opt_to_json default_id
          ] )
    ; "assignment_status", runtime_assignment_status_json ~default_id
    ; "providers", `List (List.map (runtime_inventory_entry_json ~default_id) runtimes)
    ]
;;
