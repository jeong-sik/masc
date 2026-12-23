(** Asynchronous side-effect executor for {!Masc_tui_store.Cmd.t}.

    Runs HTTP requests on {!Masc_tui_net.Io_domain}, offloads heavy JSON
    decoding onto {!Masc_tui_net.Worker_pool}, synchronizes declarative SSE
    subscriptions via {!Masc_tui_net.Sse_hub}, routes Voice commands via
    {!Masc_tui_net.Voice_runner}, handles clipboard/external URLs/editor escape
    hatch/local server auto-start, and publishes typed {!Masc_tui_store.Msg.t}
    replies back onto {!Masc_tui_net.Ui_bus}. *)

open Masc_tui_core
open Masc_tui_net
open Masc_tui_store

type bus_key =
  | Key_get of Epoch.t * string
  | Key_read of Epoch.t * string * Clock.Mono.t
  | Key_freshness of Epoch.t * Subscriptions.stream_id
  | Key_machine of Epoch.t * Masc_tui_protocol.Wire_machine_stream.subscription
  | Key_memory_diagram of Epoch.t * int
(** Coalesce snapshots for the same workspace and reconnect generation.
    The store rejects stale epochs only after the bus has been drained. *)

val equal_bus_key : bus_key -> bus_key -> bool
val hash_bus_key : bus_key -> int

type bus = (bus_key, Msg.t, Msg.t) Ui_bus.t

val create_bus :
  ?stream_capacity:int -> ?on_wake:(unit -> unit) -> unit -> bus

(** {1 Pure Endpoint, Auth & Mapping Helpers} *)

val local_operator_session_path : base_path:string -> string
(** [<base_path>/.masc/auth/local-operator.session] derived via
    {!Common.auth_dir_from_base_path} (zero hardcoded paths). *)

val local_operator_key_path : base_path:string -> string
(** [<base_path>/.masc/auth/local-operator.key] derived via
    {!Common.auth_dir_from_base_path}. *)

val local_operator_pat_path : base_path:string -> string
(** [<base_path>/.masc/auth/local-operator.pat] derived via
    {!Common.auth_dir_from_base_path}. *)

val local_login_path : string
(** Loopback-only session refresh route ([/api/v1/auth/local-login]). *)

val load_local_credential :
  ?getenv:(string -> string option) ->
  base_path:string ->
  unit ->
  Http_client.credential
(** Resolve local startup credential with precedence:
    1. [$MASC_TOKEN] when non-blank -> {!Http_client.Bearer_token}
    2. {!local_operator_session_path} when valid -> {!Http_client.Session_cookie}
    3. {!local_operator_pat_path} when non-blank -> {!Http_client.Bearer_token}
    4. {!Http_client.No_credential}.
    Never raises on missing, symlinked, or unreadable files. *)

val allow_local_credential_discovery : Cli_args.config -> bool
(** [true] iff auto-discovering local credentials under
    [<base_path>/.masc/auth/] is permitted
    for [cli]: requires {!is_local_host} [cli.host], and refuses explicit
    [--url] targets unless [--base-path] was also explicitly supplied. Never
    gates explicit [--token] or [$MASC_TOKEN]. *)

val endpoint_of_cli :
  ?getenv:(string -> string option) ->
  ?credential:Http_client.credential ->
  ?bearer_token:string option ->
  Cli_args.config ->
  Http_client.endpoint

val try_local_login_refresh :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  base_path:string ->
  Http_client.endpoint ->
  (Http_client.credential, string) result
(** Exchange [<base_path>/.masc/auth/local-operator.key] on a loopback host via
    [POST /api/v1/auth/local-login], parse the [HttpOnly] [Set-Cookie]
    [__Host-masc_session] value (never reading a cookie from the JSON body),
    persist it atomically with mode [0600] to {!local_operator_session_path},
    and return the resulting {!Http_client.Session_cookie} credential.
    Refuses non-loopback hosts without reading disk or sending HTTP traffic. *)

val msg_error_of_http : Http_client.http_error -> Msg.http_error

val is_graphql_path : string -> bool
(** [true] iff [path] targets the GraphQL endpoint ([/graphql] or
    [/graphql?...]). *)

val decode_raw_json_body :
  ?is_graphql:bool ->
  decode:(Yojson.Safe.t -> ('a, string) result) ->
  string ->
  ('a, Msg.http_error) result
(** Parse [raw_body] and decode it. When [is_graphql] is [true] and the JSON
    body carries an [errors] entry with [extensions.code = "FORBIDDEN"],
    return [Error (Msg.Http_error { status = 403; body = <message>; api_error = None })]
    before running [decode], discarding any partial [data]. *)

val chat_stream_header_timeout_sec : float
(** Streaming HTTP response header timeout ([45.0]s) for keeper chat & [/btw]
    submissions. *)

val stream_spec_of_id : Subscriptions.stream_id -> Sse_hub.Stream_spec.t
val stream_id_of_kind : Sse_hub.Stream_spec.kind -> Subscriptions.stream_id

val is_safe_external_url : string -> bool
(** [true] only for [http://] or [https://] URLs free of ASCII control
    characters and whitespace. *)

val resolve_artifact_export_dir :
  ?getenv:(string -> string option) ->
  ?is_dir:(string -> bool) ->
  base_path:string ->
  unit ->
  string
(** Resolve dynamic local artifact export directory (zero hardcoded home paths):
    [$HOME/Downloads/masc-artifacts] when [$HOME/Downloads] exists and is a
    directory, otherwise [<base_path>/.masc/exports]. *)

val build_artifact_export_filename :
  filename_stem:string -> id:string -> ext:string -> string
(** Build a sanitized filename ([<safe_stem>-<short_id>.html|.md]) rejecting
    extensions outside [.html] and [.md]. *)

val is_safe_local_export_file : string -> bool
(** [true] iff [path] is an existing regular file ending in [.html] or [.md]. *)

val is_health_body_ready : string -> bool
(** Pure [/health] readiness predicate: [true] iff [body] decodes via
    {!Masc_tui_protocol.Wire_common.decode_server_health} with [ok = true] and
    [ready <> Some false]. *)

val fetch_health_with_anon_fallback :
  fetch:
    (Http_client.endpoint ->
    (Masc_tui_protocol.Wire_common.server_health, Msg.startup_probe_error) result) ->
  Http_client.endpoint ->
  (Masc_tui_protocol.Wire_common.server_health, Msg.startup_probe_error) result
(** Probe [/health] using [ep]. If an authenticated probe fails with HTTP 401
    or 403, retry [/health] once anonymously ([credential = No_credential])
    without mutating the caller's stored endpoint so [Public_health] resolves
    [auth_methods] for the subsequent auth handshake. *)

val fetch_planning_with_tasks :
  observed_at:Clock.Mono.t ->
  fetch_planning:
    (unit ->
    (Masc_tui_protocol.Wire_planning.planning_snapshot, Msg.http_error) result) ->
  fetch_tasks:
    (unit ->
    (Masc_tui_protocol.Wire_tasks.task list, Msg.http_error) result) ->
  (Masc_tui_protocol.Wire_planning.planning_snapshot, Msg.planning_failure) result
(** Enrich the planning snapshot from Execution when it has no task rows.
    The error identifies the source that failed. *)

val chat_reattach_delay :
  acceptance:Keeper_chat_operation.State_name.t option ->
  terminal_seen:bool ->
  reattaches:int ->
  (unit, Msg.http_error) result ->
  float option
(** Seconds to wait before posting the same accepted chat request again from
    its last journal position. Acceptance records operation state; a terminal
    frame ends the stream. A clean EOF or retryable error after acceptance
    may reattach until the existing transport retries are exhausted. *)

val chat_reattach_same_instance :
  submitted_to:Http_client.workspace_guard -> Http_client.workspace_guard -> bool
(** [true] only when both guards name the same server instance: the one that
    accepted the request still answers. A missing instance on either side is
    [false]. *)

val run_chat_stream_result :
  (unit -> (unit, Msg.http_error) result) -> (unit, Msg.http_error) result
(** Run a chat stream body so unexpected exceptions (other than Eio
    cancellation and {!Io_domain.Closed}) become [Error (Msg.Transport _)] and
    are emitted as [Msg.Chat_stream_done] instead of leaking into [fork_safe]'s
    [Reply_action_ack] and leaving the stream buffer open. *)

type hub_delivery = Hub_snapshot of bus_key | Hub_event | Hub_receipt

val decode_hub_event_msgs :
  epoch:Epoch.t ->
  observed_at:Clock.Mono.t ->
  Sse_hub.hub_event ->
  (hub_delivery * Msg.t) list
(** Pure projection from a {!Sse_hub.hub_event} into zero or more bus items.
    A workspace mismatch is a retained receipt and triggers a re-handshake. A
    [/api/v1/dashboard/logs/stream] frame ([{"reset": ..., "entries": [...]}])
    becomes one [Sse_log_frame]. A view-stream frame that cannot be applied
    becomes an undecodable observer delivery. *)

val publish_hub_messages : bus -> (hub_delivery * Msg.t) list -> unit

val run_setup_login_stream :
  ?on_output:
    (text:string -> auth_url:string option -> device_code:string option -> unit) ->
  ?on_input_ready:(login_id:string option -> unit) ->
  on_interrupted:(login_id:string -> Msg.http_error -> unit) ->
  publish:
    ((Masc_tui_protocol.Wire_runtime.setup_login_receipt, Msg.http_error) result ->
    unit) ->
  stream:(on_chunk:(string -> unit) -> (unit, Msg.http_error) result) ->
  unit -> unit
(** Run a setup-login SSE stream, delivering each receipt at most once and
    closing the input for the observed login ID on error or EOF before a
    terminal receipt. A stream interruption leaves the server outcome unknown. *)

val run_github_login_stream :
  publish_chunk:(string -> unit) ->
  publish_done:
    (observation:
       Masc_tui_protocol.Wire_keeper_oauth.github_identity_observation option ->
    error:string option ->
    unit) ->
  stream:(on_chunk:(string -> unit) -> (unit, Msg.http_error) result) ->
  unit
(** Run a GitHub device-login SSE stream through {!run_chat_stream_result} so
    unexpected non-cancel exceptions in [stream] or [on_chunk] become
    [error = Some _] and always invoke [publish_done], while
    [Eio.Cancel.Cancelled] and {!Io_domain.Closed} propagate unchanged. *)

val is_local_host : string -> bool
(** [true] iff [host] refers to the local loopback interface
    (["127.0.0.1"], ["localhost"], ["::1"], or ["[::1]"], case-insensitive
    after trimming). *)

val editor_file_path : base_path:string -> Cmd.editor_target -> string option
(** Local TOML path for {!Cmd.Edit_keeper_toml} under
    [<base_path>/.masc/config/], or [None] for source read from the server.

    {b Local-only invariant}: Direct local TOML editing via [$EDITOR] is
    strictly gated in {!execute} to local loopback hosts ({!is_local_host}) or
    an owned local server. When attached to a remote [--url] host, local TOML
    [$EDITOR] execution is refused without touching local files and an error
    {!Msg.Reply_action_ack} directs the operator to Settings
    ([HTTP /api/v1/config/patch]). *)

val render_memory_diagram_payload :
  ?run_pele:(Pele.scene -> (string, string) result) ->
  ?theme_preset:Masc_tui_core.Theme.preset ->
  probe:Masc_tui_term.Probe.observation ->
  term_program:string option ->
  palette:Masc_tui_term.Palette.t option ->
  keeper:string ->
  kind:Knowledge_store.memory_diagram_kind ->
  mode:Knowledge_store.memory_diagram_mode ->
  ko:bool ->
  tz_offset_sec:int ->
  now_unix:float ->
  max_width:int ->
  chart:Masc_tui_ui.Memory_lineage.multi_diagram ->
  unit ->
  Knowledge_store.memory_diagram_payload
(** Resolve a memory diagram render request according to [kind], [mode],
    observed terminal graphics capabilities, and observed terminal palette (with
    automatic {!Masc_tui_term.Palette.of_theme} fallback from [theme_preset]
    when OSC 10/11 palette replies were not observed). Forced
    [Diagram_mode_mermaid] and [Diagram_mode_tree] render purely in memory
    without calling [run_pele]. [Diagram_mode_auto] invokes Pele SVG
    ([Single_lineage] + [Diagram_pele_card]), Pele Graph ([Single_lineage]
    formation tree, [Category_graph], [Merge_pipeline], [World_graph]), or Pele
    Chart ([Merge_metrics_chart]) when graphics are available, automatically
    falling back to Mermaid or Formation Tree text with a 1-line diagnostic note
    on any capability gap or Pele failure. *)

(** {1 Executor Lifecycle & Command Dispatch} *)

type editor_handoff = {
  pause_terminal : unit -> unit;
  resume_terminal : unit -> unit;
}

val noop_editor_handoff : editor_handoff

type t

val inspector_halfblock_max_px : int
(** Maximum dimension ([1280]px, matching the server's quantized derivative
    bucket) requested when fetching an Image Inspector preview on non-Kitty /
    non-iTerm2 terminals so large Retina screenshots stay cleanly under
    {!Png_decode.default_max_pixels}. *)

val inspector_fetch_path :
  probe:Masc_tui_term.Probe.observation ->
  term_program:string option ->
  in_tmux:bool ->
  format_png:bool ->
  string ->
  string
(** Resolve the HTTP fetch path for {!Cmd.Fetch_inspector_image}:
    - Halfblock / unsupported terminals: [?format=png&max_px=1280]
    - Kitty / iTerm2 terminals: [?format=png] when [format_png] is [true]
    - Non-attachment URLs are returned unchanged. *)

val create :
  sw:Eio.Switch.t ->
  io:Io_domain.t ->
  worker:Worker_pool.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  cli:Cli_args.config ->
  bus:bus ->
  ?credential:Http_client.credential ->
  ?bearer_token:string option ->
  ?voice_backend:Voice_runner.backend ->
  ?in_tmux:bool ->
  ?term_program:string option ->
  ?editor_handoff:editor_handoff ->
  ?music_theme:(unit -> Masc_tui_core.Theme.t * Masc_tui_term.Color.depth) ->
  ?on_editor_ready:(unit -> unit) ->
  on_quit:(Exit_reason.t -> unit) ->
  on_restart:(unit -> unit) ->
  unit ->
  t

val current_endpoint : t -> Http_client.endpoint
val set_bearer_token : t -> string option -> unit
(** Replace ([Some tok]) or clear ([None]) the runtime bearer credential on
    [t]'s endpoint and {!Sse_hub}, pinning explicit credential override so
    subsequent identity and health probes preserve the runtime selection. *)
val reset_bearer_token_to_default : t -> unit
(** Clear explicit credential override, reload the default CLI/env/local
    operator credential ([--token] / [$MASC_TOKEN] /
    [.masc/auth/local-operator.session] / [.masc/auth/local-operator.pat]),
    update [t]'s endpoint and {!Sse_hub}, and drop stale in-flight GET dedup
    entries. The health probe refreshes the discovered host credential. *)
val update_workspace_guard :
  t -> instance_id:string option -> workspace_sha256:string option -> unit

val has_pending_editor : t -> bool
(** [true] when an async pre-fetch (e.g. {!Cmd.Edit_wiki_page}) has finished
    and queued an interactive [$EDITOR] handoff waiting for the UI loop. *)

val run_pending_editor :
  ?can_launch:(unit -> bool) ->
  ?can_launch_music:(string option -> bool) ->
  ?can_launch_runtime:(unit -> bool) -> t -> unit
(** Run any queued interactive [$EDITOR] handoff synchronously on the UI loop
    so terminal pause/resume never races frame presentation. When [can_launch]
    returns [false], any stale queued handoff is discarded cleanly without
    suspending the terminal. *)

val wait_reap_pid :
  ?timeout_s:float -> ?cancelled:(unit -> bool) -> int -> (unit, string) result
(** Poll [pid] with [WNOHANG] up to [timeout_s] (default [3.0]s) or until
    [cancelled ()] becomes [true], sending [SIGKILL] and reaping on timeout or
    cancellation so wedged external helpers never hang TUI exit. *)

val execute : t -> Cmd.t -> unit
(** Dispatch one {!Cmd.t}. Asynchronous work forks onto [sw] without blocking
    the caller; {!Cmd.Open_editor_escape_hatch} and {!Cmd.Open_terminal_program}
    coordinate terminal handoff through {!editor_handoff}.

    {!Cmd.Edit_runtime_toml} opens the connected server's TOML source and
    saves through its revision-checked runtime config route.
    {!Cmd.Edit_keeper_toml} only launches [$EDITOR] and writes local TOML when
    {!is_local_host} holds for [cli.host] or an owned local server is running.
    Remote [--url] sessions refuse local TOML edits and emit an error
    {!Msg.Reply_action_ack}; {!Cmd.Edit_wiki_page} always uses HTTP GET/PUT
    with CAS and works on both local and remote servers. *)

val execute_all : t -> Cmd.t list -> unit
(** Flatten and dispatch a command list in order. *)

val shutdown : ?preserve_owned_server:bool -> t -> unit
(** Shut down {!Sse_hub}, {!Voice_runner}, and (unless
    [preserve_owned_server = true], e.g. during an in-place restart) stop any
    auto-started local {!Masc_server_lifecycle.owned_server}. *)
