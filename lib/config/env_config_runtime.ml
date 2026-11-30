open Env_config_core

(** {1 Session Configuration} *)

module Session = struct
  (** Maximum session age before cleanup (seconds).

      The MCP session store reaps entries idle longer than this, the cleanup
      loop runs every 1/10th of it, and SSE registration rejects a session
      idle longer than it. This default is unchanged by this change; the
      transport reaping that lost live sessions mid-run is driven by the
      grace period below, not by this cap. *)
  let max_age_seconds =
    get_float ~default:3600.0 "MASC_SESSION_MAX_AGE_SEC"

  (** Grace period after SSE disconnect before reaping transport session (seconds).
      Prevents "Unknown Mcp-Session-Id" errors on brief SSE interruptions.
      Agent runs routinely pause longer than 5 minutes (long tool calls, CI
      waits, builds), which used to reap a live session in the middle of a
      run and surface as "MCP HTTP session expired" on the next call. *)
  let sse_grace_period_seconds =
    get_float ~default:3600.0 "MASC_SESSION_SSE_GRACE_PERIOD_SEC"
end

(** {1 SSE Reconnect Guard} *)

module Sse_connect_guard = struct
  (* The transport read these three with its own Sys.getenv_opt wrappers, which
     is the one place in the server that did not come through this module
     (#28910). The numbers are unchanged and they are not measured against any
     resource boundary; docs/spec/09-server-transport.md described them as
     disabled by default while the code has always shipped them enabled, and
     the live server log holds no session_cooldown or window_limit rejection at
     all. Whether the default should be off is a separate decision from where
     the value is read. *)

  (** Minimum interval between SSE reconnects for one session (seconds).
      [<= 0.0] disables the per-session cooldown. *)
  let reconnect_min_interval_seconds =
    Env_setting.Float_knob.get Sse_reconnect_min_interval_s

  (** Sliding window over which reconnects are counted (seconds).
      [<= 0.0] disables the window limit. *)
  let connect_window_seconds = Env_setting.Float_knob.get Sse_connect_window_s

  (** Reconnects admitted inside one window. [<= 0] disables the window
      limit. *)
  let connect_max_in_window = Env_setting.Int_knob.get Sse_connect_max_in_window

  (* Re-readable twins of the three bindings above.  They exist so a
     test can pin the documented disable semantics — [<= 0], negative
     included — by setting the env-var and calling the thunk, without
     forking a process (the bindings above are fixed at module init).
     They deliberately use the raw [get_float]/[get_int] readers, NOT
     the [*_nonneg] variants: those clamp a negative to the default,
     which would silently turn "disable" into "default cooldown" — the
     exact regression this module's contract forbids (task-534).  The
     transport keeps reading the cached bindings; these thunks are for
     tests and any future hot-reload call site. *)
  module Re_read = struct
    let reconnect_min_interval_seconds () =
      Env_setting.Float_knob.get Sse_reconnect_min_interval_s

    let connect_window_seconds () = Env_setting.Float_knob.get Sse_connect_window_s
    let connect_max_in_window () = Env_setting.Int_knob.get Sse_connect_max_in_window
  end
end

(** {1 Executor / Domain Pool Configuration} *)

module Executor = struct
  (** Shared executor worker-domain count override.
      Env: [MASC_EXECUTOR_DOMAIN_COUNT]. Default: unset, use {!Domain_pool}'s
      host-aware recommendation.
      @category Concurrency
      @ops_class operator *)
  (* [get_int_nonneg] keeps the clamp: a negative override reads as the
     default rather than as "no domains". The name and default come from the
     declaration. *)
  let domain_count_override () =
    let n =
      get_int_nonneg
        ~default:(Env_setting.Int_knob.default Executor_domain_count)
        (Env_setting.Int_knob.env_name Executor_domain_count)
    in
    if n <= 0 then None else Some n
  ;;
end

(** {1 Local MODEL Server Configuration} *)

module Ollama = struct
  let host_env_var = "OLLAMA_HOST"

  let has_scheme_separator s =
    let len = String.length s in
    let rec loop i =
      if i + 2 >= len
      then false
      else if s.[i] = ':' && s.[i + 1] = '/' && s.[i + 2] = '/'
      then true
      else loop (i + 1)
    in
    loop 0
  ;;

  let parse_port_only raw =
    let port_str =
      String.sub raw 1 (String.length raw - 1)
      |> Masc_network_defaults.trim_trailing_slashes
    in
    match int_of_string_opt port_str with
    | Some port
      when port >= 1 && port <= 65535 && String.equal (string_of_int port) port_str ->
      Some port
    | Some _ | None -> None
  ;;

  let normalize_host_url raw =
    let trimmed = String.trim raw in
    if trimmed = ""
    then None
    else (
      let lower = String.lowercase_ascii trimmed in
      let has_http_scheme =
        String.starts_with ~prefix:"http://" lower
        || String.starts_with ~prefix:"https://" lower
      in
      if (not has_http_scheme) && has_scheme_separator trimmed
      then None
      else if (not has_http_scheme) && String.starts_with ~prefix:":" trimmed
      then
        Option.map
          (fun port ->
             Printf.sprintf "http://%s:%d" Masc_network_defaults.masc_http_default_host port)
          (parse_port_only trimmed)
      else (
        let candidate =
          if has_http_scheme
          then trimmed
          else (
            let bare = Masc_network_defaults.trim_trailing_slashes trimmed in
            if bare = "" then "" else "http://" ^ bare)
        in
        if candidate = ""
        then None
        else (
          let uri = Uri.of_string candidate in
          match Uri.host uri with
          | None -> None
          | Some host when String.trim host = "" -> None
          | Some host ->
            let uri =
              Uri.with_scheme uri (Option.map String.lowercase_ascii (Uri.scheme uri))
            in
            let uri =
              if (not has_http_scheme) && Option.is_none (Uri.port uri)
              then
                Uri.with_port
                  uri
                  (Uri.port (Uri.of_string Masc_network_defaults.ollama_default_url))
              else uri
            in
            let normalized_host = Masc_network_defaults.normalize_advertised_host host in
            let uri =
              if String.equal normalized_host host
              then uri
              else Uri.with_host uri (Some normalized_host)
            in
            Some (Uri.to_string uri |> Masc_network_defaults.trim_trailing_slashes))))
  ;;

  let resolve_server_url ?(getenv = Sys.getenv_opt) () =
    match getenv host_env_var with
    | Some raw ->
      Option.value
        ~default:Masc_network_defaults.ollama_default_url
        (normalize_host_url raw)
    | None -> Masc_network_defaults.ollama_default_url
  ;;

  let server_url = resolve_server_url ()

  let default_model =
    get_string ~default:"" "OLLAMA_DEFAULT_MODEL"
end

(** {1 Voice Bridge Configuration} *)

module Voice = struct
  (** Voice MCP HTTP request budget (seconds).

      Wraps two [run_voice_status] sites at [voice_bridge.ml:82,139]
      that drive the Voice MCP HTTP API (synthesis upload, file-form
      POST). Both shared the literal [35.0] — a single knob keeps
      uploaded-payload latency tunable fleet-wide for slow-network
      deployments. Floor 1.0s — anything smaller cannot accommodate
      even a localhost HTTP round trip with TLS handshake. *)
  let http_request_timeout_sec =
    Float.max 1.0
      (get_float ~default:35.0 "VOICE_HTTP_REQUEST_TIMEOUT_SEC")

  (** Audio test-tone subprocess budget (seconds).

      Wraps the [run_voice_status] call at [voice_bridge.ml:892] that
      spawns [sox play] for a 0.15s sine sweep. The 2.0s budget
      includes [sox] startup overhead; lowering this risks cutting
      off short tones on cold-start machines. Floor 0.2s prevents
      operators from disabling the tone via misconfiguration. *)
  let audio_test_tone_timeout_sec =
    Float.max 0.2
      (get_float ~default:2.0 "VOICE_AUDIO_TEST_TONE_TIMEOUT_SEC")
end

(** {1 Transport Configuration} *)

module Transport = struct
  type h2_mode =
    | Auto
    | H1_only
    | H2_only

  let h2_env_name = "MASC_USE_H2"
  let h2_default = Auto
  let h2_description = "HTTP mode (auto|0|h1_only|1|h2_only)"

  let h2_accepted_values =
    [ "auto", Auto
    ; "0", H1_only
    ; "h1_only", H1_only
    ; "1", H2_only
    ; "h2_only", H2_only
    ]

  (* The vocabulary is closed. Only an absent setting selects [Auto]; a present
     value outside this set is an operator error and stops startup. *)
  let h2_mode_of_string raw =
    match List.assoc_opt raw h2_accepted_values with
    | Some mode -> mode
    | None ->
      raise
        (Env_config_core.Config_error
           (Printf.sprintf
              "malformed env %s=%S (expected %s)"
              h2_env_name
              raw
              (h2_accepted_values |> List.map fst |> String.concat "|")))

  let h2_mode_to_string = function
    | Auto -> "auto"
    | H1_only -> "h1_only"
    | H2_only -> "h2_only"

  (** gRPC server port. Default: 8936. *)
  let grpc_port = get_port ~default:8936 "MASC_GRPC_PORT"

  (** Whether gRPC transport is enabled. Default: false since 2026-08-25 —
      the transport-health projection reported subscribers 0 and
      events_delivered 0 for the whole time it has been listening, while
      websocket carries primary_path and SSE carries the broadcasts.
      Accessor-shaped reader; listener lifecycle is still decided at boot. *)
  let grpc_enabled () = get_bool ~default:false "MASC_GRPC_ENABLED"

  (** gRPC client target address. Derived from grpc_port when unset. *)
  let grpc_target_opt () =
    Sys.getenv_opt "MASC_GRPC_TARGET" |> trim_opt

  (** Whether WebSocket transport is enabled. Default: true.
      Accessor-shaped reader; listener lifecycle is still decided at boot. *)
  let ws_enabled () = get_bool ~default:true "MASC_WS_ENABLED"

  (** HTTPS listener port: TLS 1.3 with ALPN [h2] and
      [http/1.1] on one port. 8937 is the WebSocket listener's default, so
      the next port is the default here. ["0"] turns the listener off. A
      value that is not a port falls back to the default, as {!get_port}
      does for the other listeners. Read once at boot. *)
  let https_port_default = 8938

  let https_port () =
    let validate_port port =
      if port = 0 then None
      else if port > 0 && port < 65536 then Some port
      else
        raise
          (Env_config_core.Config_error
             (Printf.sprintf
                "malformed env MASC_HTTPS_PORT=%d (expected 0 or TCP port in [1, 65535])"
                port))
    in
    match resolve_value "MASC_HTTPS_PORT" with
    | Unset -> Some https_port_default
    | From_toml (Config_boot_overrides.Int port) -> validate_port port
    | From_toml (Config_boot_overrides.String raw) | From_env raw ->
      (match trim_opt (Some raw) with
       | None -> Some https_port_default
       | Some s ->
         (match Safe_ops.int_of_string_safe s with
          | Some port -> validate_port port
          | None ->
            raise
              (Env_config_core.Config_error
                 (Printf.sprintf
                    "malformed env MASC_HTTPS_PORT=%S (expected 0 or TCP port in [1, 65535])"
                    s))))
    | From_toml ((Config_boot_overrides.Bool _ | Config_boot_overrides.Float _) as v) ->
      raise
        (Env_config_core.Config_error
           (Printf.sprintf
              "malformed env MASC_HTTPS_PORT=%S (expected 0 or TCP port in [1, 65535])"
              (Config_boot_overrides.typed_value_to_string v)))

  (** PEM files for the HTTPS listener. Both set: the listener serves that
      chain and key. Neither set: a self-signed pair under
      [<base-path>/.masc/tls/] is used and generated when missing or near
      expiry. One without the other refuses boot ({!Server_tls_material}). *)
  let tls_cert_file () = raw_value_opt "MASC_TLS_CERT_FILE" |> trim_opt
  let tls_key_file () = raw_value_opt "MASC_TLS_KEY_FILE" |> trim_opt

  (** Whether HTTP serving is isolated to a dedicated OCaml domain.
      Default: false. *)
  let serving_domain_enabled () =
    get_bool ~default:false "MASC_SERVING_DOMAIN_ENABLED"

  type h2_resolution =
    { value : h2_mode
    ; source : Env_config_snapshot_core.effective_source
    }

  let resolve_h2_env () =
    match Sys.getenv_opt h2_env_name with
    | None ->
      { value = h2_default; source = Env_config_snapshot_core.Default }
    | Some raw ->
      { value = h2_mode_of_string raw
      ; source = Env_config_snapshot_core.Environment
      }

  let configured_h2 = Atomic.make None

  let rec configure_h2_from_env () =
    match Atomic.get configured_h2 with
    | Some resolution -> resolution.value
    | None ->
      let resolution = resolve_h2_env () in
      if Atomic.compare_and_set configured_h2 None (Some resolution)
      then resolution.value
      else configure_h2_from_env ()

  let effective_h2_resolution () =
    match Atomic.get configured_h2 with
    | Some resolution -> resolution
    | None -> resolve_h2_env ()

  let effective_h2_mode () = (effective_h2_resolution ()).value

  let h2_snapshot_entry =
    Env_config_snapshot_collector.effective_entry
      ~default:(h2_mode_to_string h2_default)
      ~read:(fun () ->
        let resolution = effective_h2_resolution () in
        h2_mode_to_string resolution.value, resolution.source)
      h2_env_name
      h2_description

  (** Force strict auth for all HTTP endpoints. Default: false.

      Single reader for both the operator-facing listing and the enforcement.
      A second reader using Sys.getenv_opt directly with its own case-sensitive
      spelling set once made MASC_HTTP_AUTH_STRICT=TRUE and any boot override
      turn the listing on while the enforcement stayed off. A malformed
      explicit value is rejected because falling back to [false] would disable
      the requested security policy. *)
  let http_auth_strict_env_enabled () =
    get_bool ~default:false "MASC_HTTP_AUTH_STRICT"

  (** Seconds the startup watchdog waits without boot progress before it ends
      the process, clamped to [30, 600]. Default: 240.
      Re-readable within the process, but operationally a boot-time input. *)
  let startup_stall_sec () =
    let v = get_float ~default:240.0 "MASC_STARTUP_STALL_SEC" in
    Float.max 30.0 (Float.min 600.0 v)
end

(** {1 Board Configuration} *)

module Board = struct
  (** Flush interval for board persistence (seconds). Default: 30. *)
  let flush_interval_sec =
    get_float ~default:30.0 "MASC_BOARD_FLUSH_INTERVAL_SEC"

  (** Capacity of the board flusher inbox (scheduled sweep/flush messages
      enqueued by the sweeper). Single source of truth shared by the
      persistence layer, its [.mli] doc, and the stream creation site.
      Default: 1000.
      @category Concurrency
      @ops_class operator *)
  let flusher_inbox_capacity =
    Env_setting.Int_knob.get Board_flusher_inbox_capacity
end

(** {1 Tool Surface Configuration} *)

module Tools = struct
  (** Tool list page size, clamped to [10, 1024]. Default: 512.
      Re-readable within the process; not a guarantee of shell-level hot reload. *)
  let list_page_size () =
    let v = get_int ~default:512 "MASC_LIST_PAGE_SIZE" in
    max 10 (min 1024 v)

  let web_search_provider_opt () =
    raw_value_opt "MASC_WEB_SEARCH_PROVIDER" |> trim_opt

  let web_search_provider_order_opt () =
    raw_value_opt "MASC_WEB_SEARCH_PROVIDER_ORDER" |> trim_opt

  let web_search_fallbacks_opt () =
    raw_value_opt "MASC_WEB_SEARCH_FALLBACKS" |> trim_opt

  let web_search_timeout_sec () =
    let v = get_int ~default:15 "MASC_WEB_SEARCH_TIMEOUT_SEC" in
    max 1 (min 60 v)

  (* 15 min, matching the Hermes/OpenClaw web-tool cache window. The
     previous 30 s default expired before a keeper research loop could
     even repeat a query inside one turn. *)
  let web_search_cache_ttl_default_sec = 900.0

  let web_search_cache_ttl_sec () =
    let v =
      get_float
        ~default:web_search_cache_ttl_default_sec
        "MASC_WEB_SEARCH_CACHE_TTL_SEC"
    in
    if v < 0.0 then 0.0 else v

  let searxng_url_env = "MASC_SEARXNG_URL"
  let searxng_url_toml_key = "web_search.searxng_url"

  (* Blank is unset; anything else must be an http(s) URL with a host and no
     userinfo. *)
  let searxng_url_configured raw =
    let url = raw |> String.trim |> strip_trailing_slashes in
    if String.equal url ""
    then Ok None
    else (
      let uri = Uri.of_string url in
      let redacted = Url_userinfo.redact url in
      let has_userinfo =
        Option.is_some (Uri.userinfo uri) || not (String.equal url redacted)
      in
      match
        ( Uri.scheme uri |> Option.map String.lowercase_ascii
        , Uri.host uri
        , has_userinfo )
      with
      | Some ("http" | "https"), Some host, false when not (String.equal host "") ->
        Ok (Some url)
      | Some ("http" | "https"), Some host, true when not (String.equal host "") ->
        Error (Printf.sprintf "must not contain userinfo credentials (got: %s)" redacted)
      | (Some _ | None), _, _ ->
        Error (Printf.sprintf "must use http or https scheme (got: %s)" redacted))
  ;;

  (* Unset or blank is the local default instance. The value comes from
     runtime.toml or, when the variable is set, from the environment; a refusal
     names both. *)
  let searxng_base_url () =
    match raw_value_opt searxng_url_env with
    | None -> Ok Masc_network_defaults.searxng_default_url
    | Some raw ->
      (match searxng_url_configured raw with
       | Ok (Some url) -> Ok url
       | Ok None -> Ok Masc_network_defaults.searxng_default_url
       | Error detail ->
         Error
           (Printf.sprintf
              "%s (%s in the environment) %s"
              searxng_url_toml_key
              searxng_url_env
              detail))
  end

(** {1 OpenTelemetry Configuration} *)

module Otel = struct
  let enabled () =
    get_bool ~default:Masc_network_defaults.otel_default_enabled "MASC_OTEL_ENABLED"
end

(** {1 Rate Limit Bucket Configuration} *)

module Rate_bucket = struct
  (** Requests per second. Default: 100. *)
  let rate = get_float ~default:100.0 "MASC_RATE_LIMIT"

  (** Burst capacity. Default: 150. *)
  let burst = get_int ~default:150 "MASC_RATE_BURST"

  (** Per-agent requests per second. Default: 20. *)
  let agent_rate = get_float ~default:20.0 "MASC_AGENT_RATE_LIMIT"

  (** Per-agent burst capacity. Default: 50. *)
  let agent_burst = get_int ~default:50 "MASC_AGENT_RATE_BURST"
end

(** {1 AGENT_CORE SSE Bridge Configuration} *)

module Agent_core_sse = struct
  (** SSE relay retry delay after a failure, in seconds. *)
  let drain_interval_sec = 2.0
end

(** {1 Dashboard Signal Thresholds} *)

module Dashboard = struct
  (** Signal-age guardrail thresholds (seconds).
      Configurable via environment for runtime tuning without recompilation. *)

  (** Duration (seconds) after which a signal is considered stale. Default: 1200 (20 min). *)
  let signal_stale_sec =
    get_float ~default:1200.0 "MASC_DASHBOARD_SIGNAL_STALE_SEC"

  (** Duration (seconds) for borderline "quiet" warning. Default: 600 (10 min). *)
  let signal_quiet_sec =
    get_float ~default:600.0 "MASC_DASHBOARD_SIGNAL_QUIET_SEC"

  (** Duration (seconds) for a signal to count as "live". Default: 300 (5 min). *)
  let signal_live_sec =
    get_float ~default:300.0 "MASC_DASHBOARD_SIGNAL_LIVE_SEC"

  (** Keeper action-age threshold (seconds). Default: 3600 (1 hour). *)
  let keeper_action_stale_sec =
    get_float ~default:3600.0 "MASC_DASHBOARD_KEEPER_ACTION_STALE_SEC"

  (** Dashboard shell-cache pre-warm timeouts.

      The pre-warm fires once on server bootstrap. It is wrapped in two
      nested timeouts: the inner
      [Dashboard_cache.get_or_compute_with_timeout] budget covers the
      compute step only, while the outer [Eio.Time.with_timeout] also
      covers cache lookup, mutex contention and surrounding bookkeeping.
      The outer budget MUST strictly exceed the inner budget so the inner
      reports "compute timeout" rather than the fiber being killed by
      the outer wrapper. The default 30/35 split preserves the 5s
      headroom that the inline literals encoded.

      Previously hardcoded as inline literals at
      [server_dashboard_http_execution_surfaces.ml:7] (30.0) and
      [server_runtime_bootstrap.ml:1686] (35.0). On slow-disk or
      contended deployments the pre-warm dropped silently and the
      dashboard rendered cold — operators had no env to raise the
      ceiling without a rebuild ("기다려야 할 부분을 안 기다리는"
      pattern). *)
  let shell_prewarm_inner_timeout_sec =
    Float.max 1.0
      (get_float ~default:30.0 "MASC_DASHBOARD_SHELL_PREWARM_TIMEOUT_SEC")

  let shell_prewarm_outer_timeout_sec =
    Float.max 5.0
      (get_float ~default:35.0
         "MASC_DASHBOARD_SHELL_PREWARM_OUTER_TIMEOUT_SEC")

  (** Execution surface compute timeout (light + parameterized).

      Wraps two [Dashboard_cache.get_or_compute_with_timeout] sites at
      [server_dashboard_http_execution_surfaces.ml:437,449] (execution
      light/parameterized). Default 120s preserves the inline literals.
      Floor 5s ensures the budget can complete a typical projection
      hydration even under aggressive operator override. *)
  let execution_timeout_sec =
    Float.max 5.0
      (get_float ~default:120.0 "MASC_DASHBOARD_EXECUTION_TIMEOUT_SEC")

  (** Execution-trust surface compute timeout.

      Wraps [Dashboard_cache.get_or_compute_with_timeout] at
      [server_dashboard_http_execution_surfaces.ml:463] (execution-trust
      score). Default 30s preserves the inline literal. Smaller than
      [execution_timeout_sec] because the trust projection is
      intentionally lighter — keeping the split visible lets operators
      diagnose when trust scoring is the bottleneck vs. the full
      execution surface. *)
  let execution_trust_timeout_sec =
    Float.max 1.0
      (get_float ~default:30.0
         "MASC_DASHBOARD_EXECUTION_TRUST_TIMEOUT_SEC")

  (** Mission card compute timeout.

      Wraps three [Dashboard_cache.get_or_compute_with_timeout] sites at
      [server_dashboard_http_core.ml:624,633,678] (mission projections).
      Default 25s preserves the pre-extraction inline literal. Floor 1s
      protects against degenerate operator config. *)
  let briefing_timeout_sec =
    Float.max 1.0
      (get_float ~default:25.0 "MASC_DASHBOARD_MISSION_TIMEOUT_SEC")

  (** Shell render compute timeout (full path).

      Used by [Dashboard_cache.get_or_compute_with_timeout] for the full
      shell render. Default 16s preserves the pre-extraction literal at
      [server_dashboard_http_core.ml:790]. *)
  let shell_timeout_sec =
    Float.max 1.0
      (get_float ~default:16.0 "MASC_DASHBOARD_SHELL_TIMEOUT_SEC")

  (** Shell render compute timeout (light path).

      Default 8s. Must remain strictly less than [shell_timeout_sec] so
      the split-budget signal (light vs full) stays meaningful: if a
      light render takes longer than the full budget, that means light
      has accidentally taken on full's work. Floor clamps at 0.5s to
      keep the comparison meaningful even under operator override. *)
  let shell_light_timeout_sec =
    Float.max 0.5
      (get_float ~default:8.0 "MASC_DASHBOARD_SHELL_LIGHT_TIMEOUT_SEC")

  (** Maximum wall-clock for a single dashboard render
      ([Dashboard_execution.json_render]).

      Wraps the entire render pipeline including PG stalls and cold-start
      projection hydration. Default 60s preserves the pre-extraction
      literal at [dashboard_execution.ml:204]. Floor 5s ensures even
      aggressive operator overrides leave workspace for cold-start hydration.
      Render budget should comfortably exceed the longest inner compute
      budget (currently [briefing_timeout_sec] = 25s). *)
  let render_timeout_sec =
    Float.max 5.0
      (get_float ~default:60.0 "MASC_DASHBOARD_RENDER_TIMEOUT_SEC")

  (** Full-health snapshot proactive refresh timeout (seconds).

      Caps a single [/health?full=1] cache refresh attempt in
      [Server_routes_http_runtime.start_full_health_snapshot_refresh_loop].
      Default 20s (bumped from 8s) reduces F-6 fan-in tail: make_health_json
      synchronously fans 17 components, and Team BBBB2 observed 27% tail
      at 16s live override (307/24h timeouts). Bumping the floor default
      to 20s is the bridge expected to drop tail to <10% (<50/24h).
      Floor 1s prevents degenerate operator overrides.

      WORKAROUND: This is a cap raise (§4 anti-pattern signature) accepted
      as bridge until structural RFC lands (per-component health cache so
      make_health_json no longer fans 17 sync calls per refresh).
      Removal target: issue #26875 — the replacement RFC does not exist yet,
      so the issue is what carries the obligation. A cap raise whose removal
      target is unnamed does not expire, and the next one cites it as
      precedent. *)
  let full_health_refresh_timeout_sec =
    Float.max 1.0 (Env_setting.Float_knob.get Full_health_refresh_timeout_sec)

  (** Number of consecutive [/health?full=1] cache-refresh failures
      that must accumulate before
      [masc_full_health_refresh_critical_total] is incremented exactly
      once (the counter fires on the edge, not on every subsequent
      failure).  Default 5 matches the observed "still warming"
      threshold in production logs where 1-4 transient timeouts
      typically self-recover.  Floor 1 keeps the counter at least
      reachable.  *)
  let full_health_critical_failure_threshold =
    Stdlib.max 1 (Env_setting.Int_knob.get Full_health_critical_failure_threshold)
end

(** {1 Internal Timers and TTLs}

    Internal cache/GC/flush intervals. Low operational impact but
    centralized here to eliminate scattered magic 300.0/3600.0 literals. *)

module InternalTimers = struct
  (** Dashboard label "quiet" threshold (seconds, 5 min). *)
  let label_quiet_threshold_sec = 300.0

  (** Dashboard label "stuck" threshold (seconds, 15 min). *)
  let label_stuck_threshold_sec = 900.0

  (** Dashboard mission briefing cache TTL (seconds, 5 min). *)
  let briefing_cache_ttl_sec = 300.0

  (** SSE buffer TTL (seconds, 5 min). *)
  let sse_buffer_ttl_sec = 300.0

  (** Repository auto-sync interval (seconds). The repo_sync fiber in
      [server_bootstrap_loops] wakes at this cadence to fetch repositories
      with [auto_sync = true]. Default: 300 (5 min). *)
  let repo_sync_interval_sec =
    let value = Env_setting.Float_knob.get Repo_sync_interval_sec in
    if value > 0.0
    then value
    else Env_setting.Float_knob.default Repo_sync_interval_sec

  (** Rate-limit bucket staleness TTL (seconds). Buckets with no traffic for
      this long are dropped by the maintenance loop. Default: 300 (5 min). Raise
      for longer client quiet periods; lower to free memory faster under
      churn. [Rate_limit.cleanup] takes an int, so this is int-typed. *)
  let rate_limit_bucket_ttl_sec = Env_setting.Int_knob.get Rate_limit_bucket_ttl_sec
end

(** {1 Lane add-on process control} *)

module Sidecar = struct
  (** Existing shared subprocess deadline for lane add-on stop/control calls. *)
  let control_command_timeout_sec =
    Float.max 1.0 (Env_setting.Float_knob.get Sidecar_control_timeout_sec)
end

module Workspace_file = struct
  (** Maximum bytes served by the IDE workspace file endpoint in one
      response. The route rejects larger files instead of materializing
      them in memory on a server fiber.
      @category Policies
      @ops_class operator *)
  let max_read_bytes =
    max
      1
      (get_int_nonneg
         ~default:(Env_setting.Int_knob.default Workspace_file_max_read_bytes)
         (Env_setting.Int_knob.env_name Workspace_file_max_read_bytes))
end
