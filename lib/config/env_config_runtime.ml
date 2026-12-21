open Env_config_core

module Keeper_oauth = struct
  type 'a setting =
    { store_name : string
    ; toml_key : string
    ; read : unit -> 'a
    }

  (* Registered as Toml_only. These names identify slots in the boot store. *)
  let setting get shipped field =
    let toml_key = "keeper_oauth." ^ field in
    let store_name = "MASC_KEEPER_OAUTH_" ^ String.uppercase_ascii field in
    { store_name; toml_key; read = (fun () -> get ~default:(shipped toml_key) store_name) }
  ;;

  let text = setting get_string Shipped_runtime_toml.string
  let flag = setting get_bool Shipped_runtime_toml.bool
  let registration_name = text "registration_name"
  let callback_path = text "callback_path"
  let login_window_sec = setting get_int Shipped_runtime_toml.int "login_window_sec"
  let request_timeout_sec = setting get_float Shipped_runtime_toml.float "request_timeout_sec"
  let user_agent_product = text "user_agent_product"
  let cimd_enabled = flag "cimd_enabled"
  let cimd_name = text "cimd_name"
  let cimd_path = text "cimd_path"
  let cimd_loopback = flag "cimd_loopback"

  let validate_name value =
    if String.equal value "" || not (String.equal value (String.trim value))
       || String.exists Char.Ascii.is_control value
    then Error "expected a non-empty client name without surrounding whitespace or control characters"
    else Ok ()
  ;;

  (* RFC 9110 §5.6.2 token = 1*tchar (no spaces, slashes, or control chars). *)
  let is_http_token_char = function
    | '0' .. '9' | 'A' .. 'Z' | 'a' .. 'z'
    | '!' | '#' | '$' | '%' | '&' | '\'' | '*' | '+' | '-' | '.'
    | '^' | '_' | '`' | '|' | '~' -> true
    | _ -> false
  ;;

  let validate_user_agent_product value =
    if String.equal value "" || not (String.for_all is_http_token_char value)
    then
      Error
        "expected a non-empty HTTP token product name (letters, digits, or - . _ ~ without spaces or '/')"
    else Ok ()
  ;;

  (* These routes have no dashboard token. Keep them out of other route
     families and disjoint from each other before the router is built. *)
  let validate_route ~document value =
    let segment = function
      | "" | "." | ".." -> false
      | part ->
        String.for_all
          (function
            | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' | '.' | '~' -> true
            | _ -> false)
          part
    in
    match String.split_on_char '/' value with
    | "" :: parts when parts <> [] && List.for_all segment parts ->
      let namespace = Filename.dirname (Shipped_runtime_toml.string cimd_path.toml_key) in
      if not (String.equal (Filename.dirname value) namespace)
      then Error (Printf.sprintf "choose a path in %s/" namespace)
      else if Bool.equal (Filename.check_suffix value ".json") document
      then Ok ()
      else Error "use a .json path for the document and a separate non-JSON callback path"
    | _ -> Error "expected an absolute URL path with non-empty unreserved segments and no dot segments"
  ;;

  let validate_cimd_path = validate_route ~document:true

  let validate_callback_path value =
    if String.equal value (Shipped_runtime_toml.string callback_path.toml_key)
    then Ok ()
    else validate_route ~document:false value
  ;;
end

module Mcp_client_config = struct
  type 'a setting =
    { store_name : string
    ; toml_key : string
    ; read : unit -> 'a
    }

  (* Registered as Toml_only. These names identify slots in the boot store. *)
  let text ~store_name field =
    let toml_key = "mcp_client." ^ field in
    { store_name
    ; toml_key
    ; read = (fun () -> get_string ~default:(Shipped_runtime_toml.string toml_key) store_name)
    }
  ;;

  let client_name = text ~store_name:"MASC_MCP_CLIENT_NAME" "client_name"
  let client_title = text ~store_name:"MASC_MCP_CLIENT_TITLE" "client_title"

  let user_agent_product =
    text ~store_name:"MASC_MCP_CLIENT_USER_AGENT_PRODUCT" "user_agent_product"
  ;;

  let validate_name = Keeper_oauth.validate_name
  let validate_user_agent_product = Keeper_oauth.validate_user_agent_product
end

(** {1 Session Configuration} *)

module Session = struct
  let max_age_env = "MASC_SESSION_MAX_AGE_SEC"
  let max_age_toml_key = "session.max_age_sec"

  (** Maximum session age before cleanup (seconds).

      The MCP session store reaps entries idle longer than this, the cleanup
      loop runs every 1/10th of it, and SSE registration rejects a session
      idle longer than it. The transport reaping that lost live sessions
      mid-run is driven by the grace period below, not by this cap. *)
  let max_age_seconds () =
    get_float ~default:(Shipped_runtime_toml.float max_age_toml_key) max_age_env

  let sse_grace_period_env = "MASC_SESSION_SSE_GRACE_PERIOD_SEC"
  let sse_grace_period_toml_key = "session.sse_grace_period_sec"

  (** Grace period after SSE disconnect before reaping transport session (seconds).
      Prevents "Unknown Mcp-Session-Id" errors on brief SSE interruptions.
      Agent runs routinely pause longer than 5 minutes (long tool calls, CI
      waits, builds), which used to reap a live session in the middle of a
      run and surface as "MCP HTTP session expired" on the next call. *)
  let sse_grace_period_seconds () =
    get_float
      ~default:(Shipped_runtime_toml.float sse_grace_period_toml_key)
      sse_grace_period_env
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

  (* The transport reads these per check, after boot applies runtime.toml.
     Preserve finite negative values because they disable the check. *)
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
      TOML [operator.executor_domain_count] (file-owned once boot load runs).
      Default: unset/0, use {!Domain_pool}'s host-aware recommendation.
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

(** {1 Voice Bridge Configuration} *)

module Voice = struct
  (** Voice MCP HTTP request budget (seconds).

      Wraps two [run_voice_status] sites at [voice_bridge.ml:82,139]
      that drive the Voice MCP HTTP API (synthesis upload, file-form
      POST). Both shared the literal [35.0] — a single knob keeps
      uploaded-payload latency tunable fleet-wide for slow-network
      deployments. Floor 1.0s — anything smaller cannot accommodate
      even a localhost HTTP round trip with TLS handshake. *)
  let http_request_timeout_env = "VOICE_HTTP_REQUEST_TIMEOUT_SEC"
  let http_request_timeout_toml_key = "voice_bridge.http_request_timeout_sec"

  let http_request_timeout_sec () =
    Float.max 1.0
      (get_float
         ~default:(Shipped_runtime_toml.float http_request_timeout_toml_key)
         http_request_timeout_env)

  (** Audio test-tone subprocess budget (seconds).

      Wraps the [run_voice_status] call at [voice_bridge.ml:892] that
      spawns [sox play] for a 0.15s sine sweep. The 2.0s budget
      includes [sox] startup overhead; lowering this risks cutting
      off short tones on cold-start machines. Floor 0.2s prevents
      operators from disabling the tone via misconfiguration. *)
  let audio_test_tone_timeout_env = "VOICE_AUDIO_TEST_TONE_TIMEOUT_SEC"
  let audio_test_tone_timeout_toml_key = "voice_bridge.audio_test_tone_timeout_sec"

  let audio_test_tone_timeout_sec () =
    Float.max 0.2
      (get_float
         ~default:(Shipped_runtime_toml.float audio_test_tone_timeout_toml_key)
         audio_test_tone_timeout_env)
end

let positive_float ~env_name ~toml_key =
  let value = get_float ~default:(Shipped_runtime_toml.float toml_key) env_name in
  if Float.is_finite value && value > 0.0
  then value
  else
    raise
      (Config_error
         (Printf.sprintf
            "invalid config %s (%s)=%g (expected positive finite float)"
            env_name
            toml_key
            value))
;;

let positive_int ~env_name ~toml_key =
  let value = get_int ~default:(Shipped_runtime_toml.int toml_key) env_name in
  if value > 0
  then value
  else
    raise
      (Config_error
         (Printf.sprintf
            "invalid config %s (%s)=%d (expected positive int)"
            env_name
            toml_key
            value))
;;

(** {1 Transport Configuration} *)

module Transport = struct
  let tcp_listen_backlog_min = 1
  let tcp_listen_backlog () =
    max tcp_listen_backlog_min (Env_setting.Int_knob.get Tcp_listen_backlog)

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

  (** HTTPS listener port: TLS 1.3 with ALPN [h2] and [http/1.1] on one
      port. [transport] https_port of the workspace's runtime.toml, else of
      the runtime.toml this build carries; [0] turns the listener off. Any
      other value that is not a port in [\[1, 65535\]] raises
      {!Env_config_core.Config_error}. Read once at boot. *)
  (* [Toml_only]: the name is only where the boot load stores the runtime.toml
     value. A process variable of the same name is not read. *)
  let https_port_name = "MASC_HTTPS_PORT"
  let https_port_toml_key = "transport.https_port"
  let https_port_max = 65535

  let https_port () =
    let malformed shown =
      Env_config_core.Config_error
        (Printf.sprintf "%s=%s (expected 0 or a TCP port in [1,%d])" https_port_toml_key shown
           https_port_max)
    in
    let listener port =
      if port = 0 then None
      else if port > 0 && port <= https_port_max then Some port
      else raise (malformed (string_of_int port))
    in
    match resolve_value https_port_name with
    | Unset -> listener (Shipped_runtime_toml.int https_port_toml_key)
    | From_toml (Config_boot_overrides.Int port) -> listener port
    | From_toml (Config_boot_overrides.String raw) | From_env raw ->
      (match Safe_ops.int_of_string_safe (String.trim raw) with
       | Some port -> listener port
       | None -> raise (malformed (Printf.sprintf "%S" raw)))
    | From_toml ((Config_boot_overrides.Bool _ | Config_boot_overrides.Float _) as v) ->
      raise (malformed (Config_boot_overrides.typed_value_to_string v))

  (* httpun frees the bytes it has read after the request line and after
     each header line, so each of those lines must fit in this buffer. The
     lower bound is httpun's own default: a smaller buffer only refuses more.
     Each connection allocates one buffer, so the upper bound keeps a typo
     from allocating gigabytes per connection. *)
  let h1_read_buffer_size_name = "MASC_H1_READ_BUFFER_SIZE"
  let h1_read_buffer_size_toml_key = "transport.h1_read_buffer_size"
  let h1_read_buffer_size_min = 4096
  let h1_read_buffer_size_max = 1_048_576

  let h1_read_buffer_size () =
    let malformed shown =
      Env_config_core.Config_error
        (Printf.sprintf "%s=%s (expected an integer in [%d,%d])" h1_read_buffer_size_toml_key
           shown h1_read_buffer_size_min h1_read_buffer_size_max)
    in
    let in_range size =
      if size >= h1_read_buffer_size_min && size <= h1_read_buffer_size_max then size
      else raise (malformed (string_of_int size))
    in
    match resolve_value h1_read_buffer_size_name with
    | Unset -> in_range (Shipped_runtime_toml.int h1_read_buffer_size_toml_key)
    | From_toml (Config_boot_overrides.Int size) -> in_range size
    | From_toml (Config_boot_overrides.String raw) | From_env raw ->
      (match Safe_ops.int_of_string_safe (String.trim raw) with
       | Some size -> in_range size
       | None -> raise (malformed (Printf.sprintf "%S" raw)))
    | From_toml ((Config_boot_overrides.Bool _ | Config_boot_overrides.Float _) as v) ->
      raise (malformed (Config_boot_overrides.typed_value_to_string v))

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

  let startup_stall_env = "MASC_STARTUP_STALL_SEC"
  let startup_stall_toml_key = "bootstrap.startup_stall_sec"

  (** Seconds the startup watchdog waits without boot progress before it ends
      the process, clamped to [30, 600].
      Re-readable within the process, but operationally a boot-time input. *)
  let startup_stall_sec () =
    let v =
      get_float
        ~default:(Shipped_runtime_toml.float startup_stall_toml_key)
        startup_stall_env
    in
    Float.max 30.0 (Float.min 600.0 v)

  let dev_mutation_origins_env = "MASC_HTTP_DEV_MUTATION_ORIGINS"
  let dev_mutation_origins_toml_key = "transport.dev_mutation_origins"

  (* Blank is kept: it names no origin, which is how a workspace allows
     none. *)
  let dev_mutation_origins () =
    match raw_value_opt dev_mutation_origins_env with
    | Some origins -> origins
    | None -> Shipped_runtime_toml.string dev_mutation_origins_toml_key
  ;;

  let host_toml_key = "transport.host"

  let host () =
    match Env_config_core.masc_host_opt () with
    | Some host -> host
    | None -> Shipped_runtime_toml.string host_toml_key
  ;;

  let connector_preview_interval_store_name = "MASC_CONNECTOR_PREVIEW_INTERVAL_SEC"
  let connector_preview_interval_toml_key = Runtime_toml_namespace.path Transport "connector_preview_interval_sec"

  let connector_preview_interval_sec () =
    positive_float ~env_name:connector_preview_interval_store_name
      ~toml_key:connector_preview_interval_toml_key
  ;;

  let max_body_bytes_env = "MASC_MAX_BODY_BYTES"
  let max_body_bytes_toml_key = "transport.max_body_bytes"

  let max_body_bytes () =
    positive_int ~env_name:max_body_bytes_env ~toml_key:max_body_bytes_toml_key
  ;;

  let ws_max_inbound_frame_bytes_env = "MASC_WS_MAX_INBOUND_FRAME_BYTES"
  let ws_max_inbound_frame_bytes_toml_key = "transport.ws_max_inbound_frame_bytes"

  let ws_max_inbound_frame_bytes () =
    get_int_nonneg
      ~default:(Shipped_runtime_toml.int ws_max_inbound_frame_bytes_toml_key)
      ws_max_inbound_frame_bytes_env
  ;;

  let ws_max_inbound_message_bytes_env = "MASC_WS_MAX_INBOUND_MESSAGE_BYTES"
  let ws_max_inbound_message_bytes_toml_key = "transport.ws_max_inbound_message_bytes"

  let ws_max_inbound_message_bytes () =
    get_int_nonneg
      ~default:(Shipped_runtime_toml.int ws_max_inbound_message_bytes_toml_key)
      ws_max_inbound_message_bytes_env
  ;;
end

(** {1 Attachments} *)

module Attachments = struct
  let max_bytes_env = "MASC_ATTACHMENT_MAX_BYTES"
  let max_bytes_toml_key = "attachments.max_bytes"

  let max_bytes () =
    positive_int ~env_name:max_bytes_env ~toml_key:max_bytes_toml_key
  ;;

  let max_video_bytes_env = "MASC_ATTACHMENT_MAX_VIDEO_BYTES"
  let max_video_bytes_toml_key = "attachments.max_video_bytes"

  let max_video_bytes () =
    positive_int ~env_name:max_video_bytes_env ~toml_key:max_video_bytes_toml_key
  ;;
end

(** {1 Shutdown} *)

module Shutdown = struct
  let notify_delay_sec_env = "MASC_SHUTDOWN_NOTIFY_DELAY"
  let notify_delay_sec_toml_key = "shutdown.notify_delay_sec"

  let notify_delay_sec () =
    get_float_nonneg
      ~default:(Shipped_runtime_toml.float notify_delay_sec_toml_key)
      notify_delay_sec_env
  ;;

  let cleanup_timeout_sec_env = "MASC_SHUTDOWN_CLEANUP_TIMEOUT"
  let cleanup_timeout_sec_toml_key = "shutdown.cleanup_timeout_sec"

  let cleanup_timeout_sec () =
    get_float_nonneg
      ~default:(Shipped_runtime_toml.float cleanup_timeout_sec_toml_key)
      cleanup_timeout_sec_env
  ;;

  let force_timeout_sec_env = "MASC_SHUTDOWN_FORCE_TIMEOUT"
  let force_timeout_sec_toml_key = "shutdown.force_timeout_sec"

  let force_timeout_sec () =
    positive_float ~env_name:force_timeout_sec_env ~toml_key:force_timeout_sec_toml_key
  ;;
end

(** {1 Board Configuration} *)

module Board = struct
  let flush_interval_env = "MASC_BOARD_FLUSH_INTERVAL_SEC"
  let flush_interval_toml_key = "board.flush_interval_sec"

  (** Seconds between board persistence flushes. *)
  let flush_interval_sec () =
    get_float
      ~default:(Shipped_runtime_toml.float flush_interval_toml_key)
      flush_interval_env

  let flusher_inbox_min_capacity = 2

  (** Capacity of the board flusher inbox (scheduled sweep/flush messages
      enqueued by the sweeper). Single source of truth shared by the
      persistence layer, its [.mli] doc, and the stream creation site.
      Default is in the shipped [config/runtime.toml] under [[board]].
      @category Concurrency
      @ops_class operator *)
  let flusher_inbox_capacity_live () =
    max flusher_inbox_min_capacity (Env_setting.Int_knob.get Board_flusher_inbox_capacity)

  let flusher_inbox_capacity = flusher_inbox_capacity_live ()
end

(** {1 Tool Surface Configuration} *)

module Tools = struct
  let list_page_size_env = "MASC_LIST_PAGE_SIZE"
  let list_page_size_toml_key = "transport.list_page_size"

  (** Tool list page size, clamped to [10, 1024].
      Re-readable within the process; not a guarantee of shell-level hot reload. *)
  let list_page_size () =
    let v =
      get_int
        ~default:(Shipped_runtime_toml.int list_page_size_toml_key)
        list_page_size_env
    in
    max 10 (min 1024 v)

  let web_search_provider_opt () =
    raw_value_opt "MASC_WEB_SEARCH_PROVIDER" |> trim_opt

  let web_search_provider_order_opt () =
    raw_value_opt "MASC_WEB_SEARCH_PROVIDER_ORDER" |> trim_opt

  let web_search_fallbacks_opt () =
    raw_value_opt "MASC_WEB_SEARCH_FALLBACKS" |> trim_opt

  let web_search_timeout_env = "MASC_WEB_SEARCH_TIMEOUT_SEC"
  let web_search_timeout_toml_key = "web_search.timeout_sec"
  let web_search_cache_ttl_env = "MASC_WEB_SEARCH_CACHE_TTL_SEC"
  let web_search_cache_ttl_toml_key = "web_search.cache_ttl_sec"

  (* The defaults live in the runtime.toml this masc build carries, under
     [web_search], with the reason for the cache window. The workspace's
     runtime.toml comes first. *)
  let web_search_timeout_sec () =
    let v =
      get_int
        ~default:(Shipped_runtime_toml.int web_search_timeout_toml_key)
        web_search_timeout_env
    in
    max 1 (min 60 v)

  let web_search_cache_ttl_sec () =
    let v =
      get_float
        ~default:(Shipped_runtime_toml.float web_search_cache_ttl_toml_key)
        web_search_cache_ttl_env
    in
    if v < 0.0 then 0.0 else v

  let web_search_searxng_image_env = "MASC_SEARXNG_IMAGE"
  let web_search_searxng_image_toml_key = "web_search.searxng_image"

  let validate_searxng_image value =
    if String.equal (String.trim value) ""
    then Error "expected a non-empty SearXNG container image reference"
    else Ok ()
  ;;

  let web_search_searxng_image () =
    get_string
      ~default:(Shipped_runtime_toml.string web_search_searxng_image_toml_key)
      web_search_searxng_image_env
  ;;
  end

(** {1 OpenTelemetry Configuration} *)

module Otel = struct
  let enabled_env = "MASC_OTEL_ENABLED"
  let enabled_toml_key = "otel.enabled"
  let endpoint_env = "OTEL_EXPORTER_OTLP_ENDPOINT"
  let endpoint_toml_key = "otel.endpoint"

  let enabled () =
    match get_bool_opt ~ignore_blank_env:true enabled_env with
    | Some enabled -> enabled
    | None -> Shipped_runtime_toml.bool enabled_toml_key
  ;;

  let has_valid_endpoint_origin url =
    let length = String.length url in
    match String.index_opt url ':' with
    | Some scheme_end when scheme_end + 3 <= length ->
      let origin_end =
        String.index_from_opt url (scheme_end + 3) '/'
        |> Option.value ~default:length
      in
      let scheme = String.sub url 0 scheme_end |> String.lowercase_ascii in
      let origin_suffix = String.sub url scheme_end (origin_end - scheme_end) in
      Public_base_url.is_http_origin (scheme ^ origin_suffix)
    | Some _ | None -> false
  ;;

  (* Check the original origin: Uri can discard malformed explicit ports.
     Reject even an empty query delimiter, since the exporter appends its
     endpoint paths to the string. *)
  let endpoint_configured raw =
    let url = raw |> String.trim |> strip_trailing_slashes in
    if String.equal url ""
    then Ok None
    else if
      has_valid_endpoint_origin url
      && String.for_all
           (fun c -> c > ' ' && c <> '\127' && c <> '?' && c <> '#')
           url
    then Ok (Some (Host_address.normalize_loopback_base_url url))
    else
      Error
        "must be an HTTP(S) collector address with a host, an optional port from \
         1 to 65535, and no userinfo, query or fragment"
  ;;

  (* Blank counts as unset, as it does for [enabled]. *)
  let resolve_endpoint () =
    let shipped () =
      match endpoint_configured (Shipped_runtime_toml.string endpoint_toml_key) with
      | Ok (Some url) -> url
      | Ok None ->
        raise
          (Config_error
             (Printf.sprintf
                "config/runtime.toml in this masc build leaves %s blank"
                endpoint_toml_key))
      | Error detail ->
        raise
          (Config_error
             (Printf.sprintf
                "%s in this masc build's config/runtime.toml %s"
                endpoint_toml_key
                detail))
    in
    match raw_value_with_blank_env_fallback endpoint_env with
    | None -> shipped ()
    | Some raw ->
      (match endpoint_configured raw with
       | Ok (Some url) -> url
       | Ok None -> shipped ()
       | Error detail ->
         raise
           (Config_error
              (Printf.sprintf
                 "%s (%s in the environment) %s"
                 endpoint_toml_key
                 endpoint_env
                 detail)))
  ;;

  let endpoint () = if enabled () then Some (resolve_endpoint ()) else None
end

(** {1 Rate Limit Bucket Configuration} *)

(* The numbers live in the runtime.toml this masc build carries, under
   [transport]. A variable, then the workspace's runtime.toml, comes first.
   They are read when a limiter is made, after the boot load, so the
   workspace's file reaches them. *)
module Rate_bucket = struct
  let rate_env = "MASC_RATE_LIMIT"
  let rate_toml_key = "transport.rate_limit_per_sec"
  let burst_env = "MASC_RATE_BURST"
  let burst_toml_key = "transport.rate_burst"
  let agent_rate_env = "MASC_AGENT_RATE_LIMIT"
  let agent_rate_toml_key = "transport.agent_rate_limit_per_sec"
  let agent_burst_env = "MASC_AGENT_RATE_BURST"
  let agent_burst_toml_key = "transport.agent_rate_burst"

  let rate () = get_float ~default:(Shipped_runtime_toml.float rate_toml_key) rate_env
  let burst () = get_int ~default:(Shipped_runtime_toml.int burst_toml_key) burst_env

  let agent_rate () =
    get_float ~default:(Shipped_runtime_toml.float agent_rate_toml_key) agent_rate_env
  ;;

  let agent_burst () =
    get_int ~default:(Shipped_runtime_toml.int agent_burst_toml_key) agent_burst_env
  ;;
end

(** {1 AGENT_CORE SSE Bridge Configuration} *)

module Agent_core_sse = struct
  (** SSE relay retry delay after a failure, in seconds. *)
  let drain_interval_sec = 2.0
end

(** {1 Dashboard thresholds + render budgets} *)

module Dashboard = struct
  let keeper_action_stale_env = "MASC_DASHBOARD_KEEPER_ACTION_STALE_SEC"
  let keeper_action_stale_toml_key = "dashboard.keeper_action_stale_sec"

  (** Keeper action-age threshold (seconds). *)
  let keeper_action_stale_sec () =
    get_float
      ~default:(Shipped_runtime_toml.float keeper_action_stale_toml_key)
      keeper_action_stale_env

  let access_change_ring_entries_env = "MASC_DASHBOARD_ACCESS_CHANGE_RING_ENTRIES"
  let access_change_ring_entries_toml_key = "dashboard.access_change_ring_entries"

  (** How many access changes the server keeps for the Account activity tab. *)
  let access_change_ring_entries () =
    get_int
      ~default:(Shipped_runtime_toml.int access_change_ring_entries_toml_key)
      access_change_ring_entries_env
  ;;

  let activity_summary_rows_env = "MASC_DASHBOARD_ACTIVITY_SUMMARY_ROWS"
  let activity_summary_rows_toml_key = "dashboard.activity_summary_rows"

  (** How many tool-call rows one activity summary reads for one Keeper. *)
  let activity_summary_rows () =
    get_int
      ~default:(Shipped_runtime_toml.int activity_summary_rows_toml_key)
      activity_summary_rows_env
  ;;

  (** Dashboard shell-cache pre-warm timeouts.

      The pre-warm fires once on server bootstrap. It is wrapped in two
      nested timeouts: the inner
      [Dashboard_cache.get_or_compute_with_timeout] budget covers the
      compute step only, while the outer [Eio.Time.with_timeout] also
      covers cache lookup, mutex contention and surrounding bookkeeping.
      The outer budget MUST strictly exceed the inner budget so the inner
      reports "compute timeout" rather than the fiber being killed by
      the outer wrapper. The shipped 30/35 split preserves the 5s
      headroom that the inline literals encoded.

      Previously hardcoded as inline literals at
      [server_dashboard_http_execution_surfaces.ml:7] (30.0) and
      [server_runtime_bootstrap.ml:1686] (35.0). On slow-disk or
      contended deployments the pre-warm dropped silently and the
      dashboard rendered cold — operators had no env to raise the
      ceiling without a rebuild ("기다려야 할 부분을 안 기다리는"
      pattern). *)
  let shell_prewarm_inner_timeout_env = "MASC_DASHBOARD_SHELL_PREWARM_TIMEOUT_SEC"
  let shell_prewarm_inner_timeout_toml_key = "dashboard.shell_prewarm_inner_timeout_sec"

  let shell_prewarm_inner_timeout_sec () =
    Float.max 1.0
      (get_float
         ~default:(Shipped_runtime_toml.float shell_prewarm_inner_timeout_toml_key)
         shell_prewarm_inner_timeout_env)

  let shell_prewarm_outer_timeout_env = "MASC_DASHBOARD_SHELL_PREWARM_OUTER_TIMEOUT_SEC"
  let shell_prewarm_outer_timeout_toml_key = "dashboard.shell_prewarm_outer_timeout_sec"

  let shell_prewarm_outer_timeout_sec () =
    Float.max 5.0
      (get_float
         ~default:(Shipped_runtime_toml.float shell_prewarm_outer_timeout_toml_key)
         shell_prewarm_outer_timeout_env)

  (** Execution surface compute timeout (light + parameterized).

      Wraps two [Dashboard_cache.get_or_compute_with_timeout] sites at
      [server_dashboard_http_execution_surfaces.ml:437,449] (execution
      light/parameterized). The shipped 120s preserves the inline literals.
      Floor 5s ensures the budget can complete a typical projection
      hydration even under aggressive operator override. *)
  let execution_timeout_env = "MASC_DASHBOARD_EXECUTION_TIMEOUT_SEC"
  let execution_timeout_toml_key = "dashboard.execution_timeout_sec"

  let execution_timeout_sec () =
    Float.max 5.0
      (get_float
         ~default:(Shipped_runtime_toml.float execution_timeout_toml_key)
         execution_timeout_env)

  (** Execution-trust surface compute timeout.

      Wraps [Dashboard_cache.get_or_compute_with_timeout] at
      [server_dashboard_http_execution_surfaces.ml:463] (execution-trust
      score). The shipped 30s preserves the inline literal. Smaller than
      [execution_timeout_sec] because the trust projection is
      intentionally lighter — keeping the split visible lets operators
      diagnose when trust scoring is the bottleneck vs. the full
      execution surface. *)
  let execution_trust_timeout_env = "MASC_DASHBOARD_EXECUTION_TRUST_TIMEOUT_SEC"
  let execution_trust_timeout_toml_key = "dashboard.execution_trust_timeout_sec"

  let execution_trust_timeout_sec () =
    Float.max 1.0
      (get_float
         ~default:(Shipped_runtime_toml.float execution_trust_timeout_toml_key)
         execution_trust_timeout_env)

  (** Shell render compute timeout (full path).

      Used by [Dashboard_cache.get_or_compute_with_timeout] for the full
      shell render. The shipped 16s preserves the pre-extraction literal at
      [server_dashboard_http_core.ml:790]. *)
  let shell_timeout_env = "MASC_DASHBOARD_SHELL_TIMEOUT_SEC"
  let shell_timeout_toml_key = "dashboard.shell_timeout_sec"

  let shell_timeout_sec () =
    Float.max 1.0
      (get_float
         ~default:(Shipped_runtime_toml.float shell_timeout_toml_key)
         shell_timeout_env)

  (** Shell render compute timeout (light path).

      Shipped as 8s. Must remain strictly less than [shell_timeout_sec] so
      the split-budget signal (light vs full) stays meaningful: if a
      light render takes longer than the full budget, that means light
      has accidentally taken on full's work. Floor clamps at 0.5s to
      keep the comparison meaningful even under operator override. *)
  let shell_light_timeout_env = "MASC_DASHBOARD_SHELL_LIGHT_TIMEOUT_SEC"
  let shell_light_timeout_toml_key = "dashboard.shell_light_timeout_sec"

  let shell_light_timeout_sec () =
    Float.max 0.5
      (get_float
         ~default:(Shipped_runtime_toml.float shell_light_timeout_toml_key)
         shell_light_timeout_env)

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
  let full_health_refresh_timeout_sec_live () =
    Float.max 1.0 (Env_setting.Float_knob.get Full_health_refresh_timeout_sec)

  let full_health_refresh_timeout_sec =
    full_health_refresh_timeout_sec_live ()

  (** Number of consecutive [/health?full=1] cache-refresh failures
      that must accumulate before
      [masc_full_health_refresh_critical_total] is incremented exactly
      once (the counter fires on the edge, not on every subsequent
      failure).  Default 5 matches the observed "still warming"
      threshold in production logs where 1-4 transient timeouts
      typically self-recover.  Floor 1 keeps the counter at least
      reachable.  *)
  let full_health_critical_failure_threshold_live () =
    Stdlib.max 1 (Env_setting.Int_knob.get Full_health_critical_failure_threshold)

  let full_health_critical_failure_threshold =
    full_health_critical_failure_threshold_live ()
end

(** {1 Internal Timers and TTLs}

    Internal cache/GC/flush intervals. Low operational impact but
    centralized here to eliminate scattered magic 300.0/3600.0 literals. *)

module InternalTimers = struct
  (** Dashboard label "quiet" threshold (seconds, 5 min). *)
  let label_quiet_threshold_sec = 300.0

  (** Dashboard label "stuck" threshold (seconds, 15 min). *)
  let label_stuck_threshold_sec = 900.0

  (** SSE buffer TTL (seconds, 5 min). *)
  let sse_buffer_ttl_sec = 300.0
end

(** {1 Lane add-on process control} *)

module Lane_addon_control = struct
  let toml_table = "lane_addons"
  let toml_field = "control_command_timeout_sec"
  let toml_key = toml_table ^ "." ^ toml_field

  (* The boot load leaves the workspace runtime.toml value in the boot store
     under this name. Nothing reads it from the process environment: [masc
     restart] hands the server the environment of the shell that ran it, and
     the file, not that shell, sets the deadline. *)
  let store_name = "MASC_LANE_ADDON_CONTROL_COMMAND_TIMEOUT_SEC"

  (* A workspace runtime.toml without the key runs with the value in the
     runtime.toml this binary carries, so no value is written in code. It is
     read once, when this module is initialized. *)
  let shipped_runtime_toml = "runtime.toml"

  let shipped_command_timeout_sec =
    match Embedded_config.read shipped_runtime_toml with
    | None -> Error (Printf.sprintf "the server binary carries no %s" shipped_runtime_toml)
    | Some contents ->
      Result.bind (Otoml.Parser.from_string_result contents) (fun document ->
        Otoml.find_result document (Otoml.get_float ~strict:true) [ toml_table; toml_field ])
      |> Result.map_error (fun detail ->
        Printf.sprintf
          "%s in the %s the server binary carries: %s"
          toml_key
          shipped_runtime_toml
          detail)
  ;;

  (* The range is the registry row's, judged when the file is loaded, and the
     load stores a number row's value as [Float]. *)
  let command_timeout_sec () =
    match Config_boot_overrides.get_typed_opt store_name, shipped_command_timeout_sec with
    | Some (Config_boot_overrides.Float seconds), (Ok _ | Error _) -> seconds
    | ( Some
          (( Config_boot_overrides.Int _
           | Config_boot_overrides.Bool _
           | Config_boot_overrides.String _ ) as stored)
      , (Ok _ | Error _) ) ->
      raise
        (Config_error
           (Printf.sprintf
              "%s holds %s, which the runtime.toml load does not store for a number"
              toml_key
              (Config_boot_overrides.typed_value_to_string stored)))
    | None, Ok shipped -> shipped
    | None, Error message -> raise (Config_error message)
  ;;
end

module Workspace_file = struct
  (** Maximum bytes served by the IDE workspace file endpoint in one
      response. The route rejects larger files instead of materializing
      them in memory on a server fiber.
      @category Policies
      @ops_class operator *)
  let max_read_bytes_live () =
    max
      1
      (get_int_nonneg
         ~default:(Env_setting.Int_knob.default Workspace_file_max_read_bytes)
         (Env_setting.Int_knob.env_name Workspace_file_max_read_bytes))

  let max_read_bytes = max_read_bytes_live ()
end

module Server_gc = struct
  let space_overhead () =
    get_int_nonneg
      ~default:(Env_setting.Int_knob.default Gc_space_overhead)
      (Env_setting.Int_knob.env_name Gc_space_overhead)
  ;;
end

(** {1 Server memory log} *)

module Official_clients = struct
  (* [Toml_only]: the names are only where the boot load stores the runtime.toml
     values. *)
  let muse_permission_profile_env = "MASC_MUSE_PERMISSION_PROFILE"
  let muse_permission_profile_toml_key = "official_clients.muse_permission_profile"

  let muse_permission_profile () =
    get_string
      ~default:(Shipped_runtime_toml.string muse_permission_profile_toml_key)
      muse_permission_profile_env
  ;;

  let client_name_env = "MASC_OFFICIAL_CLIENTS_CLIENT_NAME"
  let client_name_toml_key = "official_clients.client_name"

  let client_name () =
    get_string
      ~default:(Shipped_runtime_toml.string client_name_toml_key)
      client_name_env
  ;;

  let client_title_env = "MASC_OFFICIAL_CLIENTS_CLIENT_TITLE"
  let client_title_toml_key = "official_clients.client_title"

  let client_title () =
    get_string
      ~default:(Shipped_runtime_toml.string client_title_toml_key)
      client_title_env
  ;;
end

module Process_memory_log = struct
  (* Both rows are [Toml_only]: these names are only where the boot load
     stores the runtime.toml values, and the process environment is not read
     once the loader has declared them. *)
  let enabled_env = "MASC_PROCESS_MEMORY_LOG_ENABLED"
  let enabled_toml_key = "process_memory_log.enabled"

  let enabled () =
    get_bool ~default:(Shipped_runtime_toml.bool enabled_toml_key) enabled_env
  ;;

  let interval_env = "MASC_PROCESS_MEMORY_LOG_INTERVAL_SEC"
  let interval_toml_key = "process_memory_log.interval_sec"

  (* A smaller value would turn the sampling loop into a busy loop. The
     registry row's range repeats it, so the load refuses a smaller value
     before this floor is ever reached. *)
  let interval_min_sec = 1.0

  let interval_sec () =
    Float.max
      interval_min_sec
      (get_float ~default:(Shipped_runtime_toml.float interval_toml_key) interval_env)
  ;;
end
