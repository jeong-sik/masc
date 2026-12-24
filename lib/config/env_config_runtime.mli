(** Env_config_runtime — runtime knobs grouped by subsystem.

    Surface flows through [include Env_config_runtime] in
    {!Env_config}, so callers reach values as
    [Env_config.<Module>.<field>].

    Most fields are module-level [let] bindings cached at process
    startup; the few [unit ->] thunks document re-readable values
    that operators may flip at runtime (boolean env flags,
    optional env-vars). *)

(** Keeper OAuth configuration. Each reader consults the file-owned boot
    value and then the default shipped in [config/runtime.toml]. *)
module Keeper_oauth : sig
  type 'a setting = private
    { store_name : string
    ; toml_key : string
    ; read : unit -> 'a
    }

  val registration_name : string setting
  val callback_path : string setting
  val login_window_sec : int setting
  val request_timeout_sec : float setting
  val user_agent_product : string setting
  val cimd_enabled : bool setting
  val cimd_name : string setting
  val cimd_path : string setting
  val cimd_loopback : bool setting
  val validate_name : string -> (unit, string) result
  val validate_user_agent_product : string -> (unit, string) result
  val validate_callback_path : string -> (unit, string) result
  val validate_cimd_path : string -> (unit, string) result
  (** Custom paths share the reserved OAuth directory. JSON files belong
      to client documents. The built-in callback also remains available. *)
end

(** Outbound MCP client identity configuration. Each reader consults the
    file-owned boot value and then the default shipped in [config/runtime.toml]. *)
module Mcp_client_config : sig
  type 'a setting = private
    { store_name : string
    ; toml_key : string
    ; read : unit -> 'a
    }

  val client_name : string setting
  val client_title : string setting
  val user_agent_product : string setting
  val validate_name : string -> (unit, string) result
  val validate_user_agent_product : string -> (unit, string) result
end

(** {1 Session} *)

module Session : sig
  val max_age_env : string
  val max_age_toml_key : string

  val max_age_seconds : unit -> float
  (** [session.max_age_sec]: seconds an idle MCP session lives. The cleanup
      loop runs every tenth of it. *)

  val sse_grace_period_env : string
  val sse_grace_period_toml_key : string

  val sse_grace_period_seconds : unit -> float
  (** [session.sse_grace_period_sec]: seconds a transport session is kept
      after its SSE stream closes. *)
end

(** {1 SSE reconnect guard} *)

module Sse_connect_guard : sig
  val reconnect_min_interval_seconds : float
  (** Minimum interval between SSE reconnects for one session.
      [<= 0.0] disables the per-session cooldown. *)

  val connect_window_seconds : float
  (** Sliding window over which reconnects are counted.
      [<= 0.0] disables the window limit. *)

  val connect_max_in_window : int
  (** Reconnects admitted inside one window. [<= 0] disables the window
      limit. *)

  (** The transport reads these at each check so boot-time TOML values reach
      it. Finite non-positive values disable the corresponding check. *)
  module Re_read : sig
    val reconnect_min_interval_seconds : unit -> float
    val connect_window_seconds : unit -> float
    val connect_max_in_window : unit -> int
  end
end

(** {1 Executor / Domain Pool} *)

module Executor : sig
  val domain_count_override : unit -> int option
  (** Optional override for the shared Eio executor domain count.

      TOML [operator.executor_domain_count] (file-owned once boot load runs).
      Unset, non-integer, zero, and negative values return [None], letting
      {!Domain_pool} choose its recommended count. *)
end

(** {1 Voice bridge} *)

module Voice : sig
  val http_request_timeout_env : string
  val http_request_timeout_toml_key : string

  val http_request_timeout_sec : unit -> float
  (** [voice_bridge.http_request_timeout_sec], at least 1.0. *)

  val audio_test_tone_timeout_env : string
  val audio_test_tone_timeout_toml_key : string

  val audio_test_tone_timeout_sec : unit -> float
  (** [voice_bridge.audio_test_tone_timeout_sec], at least 0.2. *)

  val whisper_model_url_env : string
  val whisper_model_url_toml_key : string

  val validate_whisper_model_url : string -> (unit, string) result

  val whisper_model_url : unit -> string
  (** [voice_bridge.whisper_model_url] as it is written. *)

  (** The speech model setup downloads for whisper-cli. *)
  type whisper_model =
    { url : string
    ; file_name : string  (** the last part of the address *)
    }

  val whisper_model : unit -> whisper_model
  (** [voice_bridge.whisper_model_url], read apart. Raises
      {!Env_config_core.Config_error} for a value the settings check refuses. *)
end

(** {1 Transport} *)

module Transport : sig
  type h2_mode =
    | Auto
    | H1_only
    | H2_only

  val h2_mode_of_string : string -> h2_mode
  val h2_mode_to_string : h2_mode -> string
  val configure_h2_from_env : unit -> h2_mode
  val effective_h2_mode : unit -> h2_mode
  val h2_snapshot_entry : Env_config_snapshot_collector.t

  val tcp_listen_backlog_min : int
  val tcp_listen_backlog : unit -> int
  (** [transport.tcp_listen_backlog] for new listeners. An environment
      override takes precedence and is floored at [tcp_listen_backlog_min]. *)

  val https_port_name : string
  (** The registry name of {!https_port}. The setting is read from
      runtime.toml only. *)

  val https_port_toml_key : string
  (** ["transport.https_port"]. *)

  val https_port_max : int
  (** The largest TCP port, [65535]. *)

  val https_port : unit -> int option
  (** The HTTPS listener port (TLS 1.3, ALPN [h2] and [http/1.1]), from
      [transport] https_port of the workspace's runtime.toml, else of the
      runtime.toml this build carries. [None] when the value is [0]: no HTTPS
      listener. Any other value that is not a port in [\[1, 65535\]] raises
      {!Env_config_core.Config_error}. *)

  val h1_read_buffer_size_name : string
  (** The registry name of {!h1_read_buffer_size}. The setting is read from
      runtime.toml only. *)

  val h1_read_buffer_size_toml_key : string
  (** ["transport.h1_read_buffer_size"]. *)

  val h1_read_buffer_size_min : int
  val h1_read_buffer_size_max : int
  (** The bounds of {!h1_read_buffer_size}, inclusive. *)

  val h1_read_buffer_size : unit -> int
  (** Bytes an HTTP/1.1 connection reads a request into. The request line,
      and each header line, must fit in it, or the request is refused before
      any route runs. TOML [transport.h1_read_buffer_size], else the value of
      the runtime.toml this build carries. A value outside
      [\[h1_read_buffer_size_min, h1_read_buffer_size_max\]] raises
      {!Env_config_core.Config_error}. *)

  val tls_cert_file : unit -> string option
  (** [MASC_TLS_CERT_FILE] or TOML [transport.tls_cert_file]: a PEM
      certificate chain for the HTTPS listener. Set together with
      {!tls_key_file}; unset, the server uses a self-signed pair under
      [<base-path>/.masc/tls/]. *)

  val tls_key_file : unit -> string option
  (** [MASC_TLS_KEY_FILE] or TOML [transport.tls_key_file]: the PEM private
      key that belongs to {!tls_cert_file}. *)

  val serving_domain_enabled : unit -> bool

  val startup_stall_env : string
  val startup_stall_toml_key : string

  val startup_stall_sec : unit -> float
  (** [bootstrap.startup_stall_sec], clamped to [30, 600]. *)

  val dev_mutation_origins_env : string
  val dev_mutation_origins_toml_key : string

  val dev_mutation_origins : unit -> string
  (** Comma-separated origins of local development servers, such as the
      dashboard's Vite server, that may send writes:
      [MASC_HTTP_DEV_MUTATION_ORIGINS], then TOML
      [transport.dev_mutation_origins], then the shipped config/runtime.toml
      ({!Shipped_runtime_toml}). Blank names no origin. The origins are parsed
      by [Server_auth_config.resolve], not here. *)

  val host_toml_key : string

  val host : unit -> string
  (** The address a server binds and a command reaches it at: [MASC_HOST],
      then TOML [transport.host] once the workspace's runtime.toml is
      applied, then the shipped config/runtime.toml. A server takes its bind
      address before that file is applied, so
      [Server_bootstrap_http.resolve_host] reads the workspace's key itself. *)

  val connector_preview_interval_store_name : string
  val connector_preview_interval_toml_key : string
  val connector_preview_interval_sec : unit -> float
  (** [transport.connector_preview_interval_sec] batches Slack and Discord
      preview edits. Terminal delivery is independent of this interval. *)

  val mcp_task_after_store_name : string
  val mcp_task_after_toml_key : string
  val mcp_task_after_sec : unit -> float
  (** [transport.mcp_task_after_sec]: how long a [tools/call] from a client that
      declared the MCP task extension may run before it is answered with a
      [taskId]. It chooses the shape of the answer and ends nothing. *)

  val max_body_bytes_env : string
  val max_body_bytes_toml_key : string

  val max_body_bytes : unit -> int
  (** [transport.max_body_bytes]: maximum HTTP request body size in bytes,
      strictly positive. Raises {!Env_config_core.Config_error} on non-positive
      or malformed values. *)

  val ws_max_inbound_frame_bytes_env : string
  val ws_max_inbound_frame_bytes_toml_key : string

  val ws_max_inbound_frame_bytes : unit -> int
  (** [transport.ws_max_inbound_frame_bytes]: maximum inbound WebSocket frame
      payload size in bytes; [0] disables the gate. *)

  val ws_max_inbound_message_bytes_env : string
  val ws_max_inbound_message_bytes_toml_key : string

  val ws_max_inbound_message_bytes : unit -> int
  (** [transport.ws_max_inbound_message_bytes]: maximum accumulated inbound
      WebSocket message payload size in bytes; [0] disables the gate. *)
end

(** {1 Attachments} *)

module Attachments : sig
  val max_bytes_env : string
  val max_bytes_toml_key : string

  val max_bytes : unit -> int
  (** [attachments.max_bytes]: maximum non-video attachment payload size in
      bytes, strictly positive. *)

  val max_video_bytes_env : string
  val max_video_bytes_toml_key : string

  val max_video_bytes : unit -> int
  (** [attachments.max_video_bytes]: maximum video attachment payload size in
      bytes, strictly positive. *)
end

(** {1 Shutdown} *)

module Shutdown : sig
  val notify_delay_sec_env : string
  val notify_delay_sec_toml_key : string

  val notify_delay_sec : unit -> float
  (** [shutdown.notify_delay_sec]: delay after the SSE shutdown notice before
      cleanup hooks run, non-negative. *)

  val cleanup_timeout_sec_env : string
  val cleanup_timeout_sec_toml_key : string

  val cleanup_timeout_sec : unit -> float
  (** [shutdown.cleanup_timeout_sec]: timeout for shutdown cleanup hooks,
      non-negative. *)

  val force_timeout_sec_env : string
  val force_timeout_sec_toml_key : string

  val force_timeout_sec : unit -> float
  (** [shutdown.force_timeout_sec]: total shutdown deadline before forced exit,
      strictly positive. *)
end

(** {1 Board persistence} *)

module Board : sig
  val flush_interval_env : string
  val flush_interval_toml_key : string

  val flush_interval_sec : unit -> float
  (** [board.flush_interval_sec]: seconds between board persistence
      flushes. *)

  val flusher_inbox_min_capacity : int
  (** A sweep and a flush can become due together and must fit as one batch. *)

  val flusher_inbox_capacity_live : unit -> int
  (** [board.flusher_inbox_capacity]: re-readable capacity of the board flusher
      inbox so boot-time [runtime.toml] overrides reach new stores. Smaller
      environment overrides are raised to [flusher_inbox_min_capacity]. *)

  val flusher_inbox_capacity : int
  (** Module initialization value. New stores use [flusher_inbox_capacity_live]. *)
end

(** {1 Tool surface} *)

module Tools : sig
  val list_page_size_env : string
  val list_page_size_toml_key : string

  val list_page_size : unit -> int
  (** [transport.list_page_size]: items one MCP list page holds (tools,
      resources, resource templates, prompts), clamped to [10, 1024]. *)

  val web_search_provider_opt : unit -> string option
  val web_search_provider_order_opt : unit -> string option
  val web_search_fallbacks_opt : unit -> string option
  val web_search_timeout_env : string
  val web_search_timeout_toml_key : string
  val web_search_timeout_sec : unit -> int
  (** Seconds one web-search request may take, within 1 to 60: the
      workspace's runtime.toml, then the runtime.toml of this masc build
      ({!Shipped_runtime_toml}). *)

  val web_search_cache_ttl_env : string
  val web_search_cache_ttl_toml_key : string
  val web_search_cache_ttl_sec : unit -> float
  (** Seconds a web-search or web-fetch result stays cached, read the same
      way. *)

  val web_search_searxng_image_env : string
  val web_search_searxng_image_toml_key : string

  val validate_searxng_image : string -> (unit, string) result
  (** Reject blank SearXNG container image references. *)

  val web_search_searxng_image : unit -> string
  (** Pinned SearXNG container image reference from TOML
      [web_search.searxng_image], falling back to {!Shipped_runtime_toml}. *)
end

(** {1 OpenTelemetry} *)

module Otel : sig
  val enabled_env : string
  val enabled_toml_key : string
  val endpoint_env : string
  val endpoint_toml_key : string

  val enabled : unit -> bool
  (** [MASC_OTEL_ENABLED], then TOML [otel.enabled], then the shipped
      config/runtime.toml ({!Shipped_runtime_toml}). Blank counts as unset. A
      malformed value raises {!Env_config_core.Config_error}. *)

  val endpoint_configured : string -> (string option, string) result
  (** What an [otel.endpoint] value names, without trailing slashes and with a
      loopback name written as [127.0.0.1]
      ({!Host_address.normalize_loopback_base_url}). Blank is [Ok None]. A
      value must be an HTTP(S) address with a host, an optional port from
      1 through 65535, and no userinfo, query or fragment. An optional
      collector path is preserved. Invalid values return [Error] without
      exposing the configured address. runtime.toml validation and
      {!endpoint} both use this rule. *)

  val endpoint : unit -> string option
  (** [None] while export is disabled, without reading the collector
      setting. While enabled, use [OTEL_EXPORTER_OTLP_ENDPOINT], then TOML
      [otel.endpoint], then the shipped config/runtime.toml. Blank counts as
      unset. A refused value raises {!Env_config_core.Config_error}. *)
end

(** {1 Rate limit bucket} *)

(** The request rate limits, read when a limiter is made: the variable, then
    the workspace's runtime.toml, then the runtime.toml of this masc build
    ({!Shipped_runtime_toml}). *)
module Rate_bucket : sig
  val rate_env : string
  val rate_toml_key : string
  val rate : unit -> float
  (** Requests per second of one client address's bucket. *)

  val burst_env : string
  val burst_toml_key : string
  val burst : unit -> int
  (** Burst capacity of one client address's bucket. *)

  val agent_rate_env : string
  val agent_rate_toml_key : string
  val agent_rate : unit -> float
  (** Requests per second of one resolved agent's or token's bucket. *)

  val agent_burst_env : string
  val agent_burst_toml_key : string
  val agent_burst : unit -> int
  (** Burst capacity of one resolved agent's or token's bucket. *)
end

(** {1 AGENT_CORE SSE bridge} *)

module Agent_core_sse : sig
  val drain_interval_sec : float
end

(** {1 Dashboard thresholds + render budgets} *)

module Dashboard : sig
  val keeper_action_stale_env : string
  val keeper_action_stale_toml_key : string

  val keeper_action_stale_sec : unit -> float
  (** [dashboard.keeper_action_stale_sec]: seconds a waiting Keeper with
      pending work may go without progress before the composite view advises a
      diagnostic probe. *)

  val access_change_ring_entries_env : string
  val access_change_ring_entries_toml_key : string

  val access_change_ring_entries : unit -> int
  (** [dashboard.access_change_ring_entries]: how many of the newest access
      changes the server keeps for the Account activity tab, at least 1. The
      value is not clamped: a value below 1 is refused where the ring is made. *)

  val activity_summary_rows_env : string
  val activity_summary_rows_toml_key : string

  val activity_summary_rows : unit -> int
  (** [dashboard.activity_summary_rows]: how many tool-call rows one activity
      summary reads for one Keeper, at least 1. A value below 1 is refused
      where the summary reads. *)

  val agent_quiet_threshold_env : string
  val agent_quiet_threshold_toml_key : string

  val agent_quiet_threshold_sec : unit -> float
  (** [dashboard.agent_quiet_threshold_sec]: seconds without activity after
      which a label calls an agent quiet, until the operator sets another value
      while the server runs. *)

  val agent_stuck_threshold_env : string
  val agent_stuck_threshold_toml_key : string

  val agent_stuck_threshold_sec : unit -> float
  (** [dashboard.agent_stuck_threshold_sec]: the same for stuck. *)
end

(** {1 Internal timers / cache TTLs} *)

module InternalTimers : sig
  val sse_buffer_ttl_sec : float
end

(** {1 Lane add-on process control} *)

module Lane_addon_control : sig
  val toml_key : string
  (** ["lane_addons.control_command_timeout_sec"] in runtime.toml. *)

  val store_name : string
  (** The name the boot load stores the runtime.toml value under. *)

  val shipped_command_timeout_sec : (float, string) result
  (** The value in the runtime.toml the server binary carries. *)

  val command_timeout_sec : unit -> float
  (** Seconds one control command against a Lane Add-on's container engine
      may take: the workspace runtime.toml value applied at boot, else
      {!shipped_command_timeout_sec}. The process environment is not read.
      Raises [Env_config_core.Config_error] when the boot store holds
      something other than a number for {!store_name}, or when neither the
      store nor the binary's runtime.toml has a number. *)
end

(** {1 Workspace file endpoint limits} *)

module Workspace_file : sig
  val max_read_bytes_live : unit -> int
  (** [operator.workspace_file_max_read_bytes], floored at 1. *)

  val max_read_bytes : int
end

(** {1 Server GC tuning} *)

module Server_gc : sig
  val space_overhead : unit -> int
  (** [operator.gc_space_overhead]: OCaml GC [space_overhead] applied when
      [OCAMLRUNPARAM] is unset, non-negative. *)
end

(** {1 Official clients} *)

(** What MASC writes into the home of an official client's host. *)
module Official_clients : sig
  val muse_permission_profile_env : string
  val muse_permission_profile_toml_key : string

  val muse_permission_profile : unit -> string
  (** [official_clients.muse_permission_profile]: the permission profile a
      Muse Code host runs under, written into the settings of its own HOME
      ([Runtime_muse_home.prepare]). Raises {!Env_config_core.Config_error}
      when the value is not a string, or when this build's runtime.toml has
      none. *)

  val client_name_env : string
  val client_name_toml_key : string

  val client_name : unit -> string
  (** [official_clients.client_name]: outbound [clientInfo.name] sent when
      MASC initializes official client hosts (ACP and Codex app-server). *)

  val client_title_env : string
  val client_title_toml_key : string

  val client_title : unit -> string
  (** [official_clients.client_title]: outbound [clientInfo.title] sent when
      MASC initializes Codex app-server hosts. *)

  val admission_timeout_env : string
  val admission_timeout_toml_key : string

  val admission_timeout_sec : unit -> float
  (** [official_clients.admission_timeout_sec]: seconds Claude Code and Codex
      may stay silent before they have taken a turn's request. No window runs
      after that: the turn ends on the client's answer, its exit, the owner's
      cancel or a protocol error. *)

  val session_idle_env : string
  val session_idle_toml_key : string

  val session_idle_sec : unit -> float
  (** [official_clients.session_idle_sec]: seconds an unused ACP client process
      is kept. *)

  val context_rollover_threshold_env : string
  val context_rollover_threshold_toml_key : string

  val context_rollover_threshold : unit -> float
  (** [official_clients.context_rollover_threshold]: the share of its context
      window an ACP session may use, for a model that states no
      [context-rollover-threshold] of its own. *)

  val compaction_keep_ratio_env : string
  val compaction_keep_ratio_toml_key : string

  val compaction_keep_ratio : unit -> float
  (** [official_clients.compaction_keep_ratio]: the share of the newest history
      a summary leaves as it is, for a model that states no
      [compaction-keep-ratio] of its own. *)
end

(** {1 Server memory log} *)

(** The periodic line the server writes about its own memory (#30673). Both
    are read once, when the server starts the sampling fiber. *)
module Process_memory_log : sig
  val enabled_env : string
  val enabled_toml_key : string

  val enabled : unit -> bool
  (** [process_memory_log.enabled]: whether the server writes the line. *)

  val interval_env : string
  val interval_toml_key : string

  val interval_min_sec : float
  (** The smallest interval the reader returns, [1.0]. *)

  val interval_sec : unit -> float
  (** [process_memory_log.interval_sec]: seconds between two lines, at least
      {!interval_min_sec}. *)
end
