(** Mcp_server — MCP server runtime: resource catalogue,
    runtime state, SSE broadcaster.

    Splits into three concerns:
    - {b Icon + resource catalogue} — the static
      [resources] / [resource_templates] tables advertised
      to the MCP client during initialisation, plus the
      themed-SVG icon helper.
    - {b Server state} — the runtime record threaded
      through every request handler.  [Eio.Switch.t] and
      friends are kept optional for explicit pure test/replay
      construction through {!For_testing.create_state}.
    - {b SSE broadcast} — atomic callback ref consumed by
      the HTTP / SSE transport.

    Internal helpers stay private at this boundary
    ([svg_icon_data_uri], [server_icons],
    [make_resource_template] (callers use the static
    {!resource_templates} list, not the constructor)).

    Icons are attached to the server implementation only. Resources, resource
    templates and tools do not carry one: theirs were derived from [mime_type]
    and from the read-only tool capability, both of which the client already
    reads off the same object. *)

(** {1 MCP icons} *)

type mcp_icon = {
  src : string;
  mime_type : string option;
  sizes : string list;
}

val icon_to_json : mcp_icon -> Yojson.Safe.t
val themed_icon : label:string -> bg:string -> fg:string -> mcp_icon

(** {1 Server identity + capabilities} *)

val server_info : Yojson.Safe.t
val capabilities : Yojson.Safe.t

(** {1 Cache hints}

    [ttlMs] and [cacheScope] are required on every [CacheableResult]
    (MCP 2026-07-28): [tools/list], [prompts/list], [resources/list],
    [resources/read], [resources/templates/list] and [server/discover].
    Handlers pick one of the two hints below rather than writing their own
    numbers. *)

type cache_scope = Public | Private

type cache_hint = {
  ttl_ms : int;
  scope : cache_scope;
}

val live_state_cache_hint : cache_hint
(** Workspace state that moves and is scoped to the presented credential. *)

val static_catalogue_cache_hint : cache_hint
(** Catalogues fixed by the running binary; shared caches may hold them. *)

val cache_hint_fields : cache_hint -> (string * Yojson.Safe.t) list
(** The [ttlMs] / [cacheScope] pair to splice into a result object. *)

(** {1 Vendor [_meta] keys}

    Tool, Resource and the list results are closed shapes in MCP 2026-07-28:
    they have no index signature, so this server's own fields live under
    [_meta] rather than beside the spec's. All keys below share one vendor
    prefix, the reverse-DNS form of the repository host in
    [serverInfo.websiteUrl]; the prefix itself stays private to the
    implementation. *)

val tool_catalog_meta_key : string
val tool_usage_meta_key : string
val list_page_meta_key : string
val tool_call_meta_key : string
val server_meta_key : string

val meta_field :
  key:string -> (string * Yojson.Safe.t) list -> (string * Yojson.Safe.t) list
(** [meta_field ~key fields] is the single-entry [_meta] member carrying
    [fields], or the empty list when [fields] is empty. *)

(** {1 Resource catalogue} *)

type mcp_resource = {
  uri : string;
  name : string;
  title : string option;
  description : string;
  mime_type : string;
  annotations : Yojson.Safe.t option;
  size : int option;
}

type mcp_resource_template = {
  uri_template : string;
  name : string;
  title : string option;
  description : string;
  mime_type : string;
  annotations : Yojson.Safe.t option;
}

val resource_to_json : mcp_resource -> Yojson.Safe.t
val resource_template_to_json : mcp_resource_template -> Yojson.Safe.t

val make_resource :
  ?title:string ->
  ?annotations:Yojson.Safe.t ->
  ?size:int ->
  uri:string ->
  name:string ->
  description:string ->
  mime_type:string ->
  unit ->
  mcp_resource

val resources : mcp_resource list
val resource_templates : mcp_resource_template list

(** {1 Resource URI parsing} *)

val parse_masc_resource_uri : string -> string * Uri.t
(** [parse_masc_resource_uri uri_str] parses a
    [masc://...] URI into [(resource_id, uri)] where
    [resource_id] joins the host + path segments with [/]
    and [uri] is the parsed [Uri.t] for downstream query
    extraction.  Falls through with [(uri_str, uri)] when
    the scheme is not [masc] (caller decides). *)

val int_query_param :
  Uri.t -> string -> default:int -> int
(** Reads an integer query parameter from [uri] with
    [default] fallback when missing or unparseable. *)

(** {1 Event log reader} *)

val read_event_lines :
  Workspace.config -> limit:int -> string list
(** Reads up to [limit] most-recent event lines from the
    activity-events JSONL log under [config].  Lines are
    raw strings — caller decides whether to parse via
    {!Yojson.Safe.from_string} or treat as opaque. *)

(** {1 Server state} *)

type publication_recovery_runtime
(** Opaque live handle. The handle identity is stable for the process-lifetime
    workspace while its private state performs one typed initialization
    transition. Callers can observe it but cannot mutate the cell. *)
type publication_recovery_runtime_snapshot

module Workspace_scope_epoch : sig
  type t

  val equal : t -> t -> bool
  val to_string : t -> string
end
(** Opaque identity of one active workspace configuration. A successful
    replacement gets a new epoch even if its paths match an earlier scope. *)

type workspace_scope_lifetime

type workspace_scope = private
  { config : Workspace.config
  ; publication_recovery : publication_recovery_runtime
  ; epoch : Workspace_scope_epoch.t
  ; lifetime : workspace_scope_lifetime
  }
(** One immutable snapshot of the active workspace configuration carrying the
    same process-lifetime recovery handle. Runtime availability and the
    registry are one atomic fact inside that handle.
    {!For_testing.create_state} carries the explicit [Non_runtime] state. *)

type workspace_runtime

type server_state = private {
  workspace_runtime : workspace_runtime;
  session_registry : Session.registry;
  on_sse_broadcast :
    (Yojson.Safe.t -> unit) option Atomic.t;
  sw : Eio.Switch.t option;
  proc_mgr : Eio_unix.Process.mgr_ty Eio.Resource.t option;
  fs : Eio.Fs.dir_ty Eio.Path.t option;
  clock : float Eio.Time.clock_ty Eio.Resource.t option;
  mono_clock : Eio.Time.Mono.ty Eio.Resource.t option;
  net : Eio_context.eio_net option;
}
(** Runtime state threaded through every request handler.
    The opaque [workspace_runtime] owns the one atomic scope and the
    process-fixed MASC root, so callers can observe snapshots but cannot
    mutate the cell directly. Eio handles are [option] because
    {!For_testing.create_state} supports pure replay and test harnesses without
    an active switch. *)

val workspace_scope : server_state -> workspace_scope
(** Current immutable workspace runtime snapshot. *)

val workspace_scope_replaced : workspace_scope -> unit Eio.Promise.t
(** Resolves after this scope has been replaced. Consumers can subscribe even
    if the replacement happened before they began awaiting the promise. A
    pending promise does not prove the scope is still current: replacement and
    notification are separate steps. A stream must bind and validate its own
    scope evidence across publication and consumption. *)

type model_metrics_24h_rest_expiry = Awaiting_warmer | Warmer_sampled_past_expiry

val model_metrics_24h_changes : workspace_scope -> unit Eio.Stream.t
(** The scope's coalesced warmer wake queue. *)

val signal_model_metrics_24h_change : workspace_scope -> unit
(** Wake the scope's warmer without publishing a Dashboard observation. *)

val pending_model_metrics_24h_deadline : workspace_scope -> float option
(** The earliest outstanding expiry carried by a REST response. *)

val remember_model_metrics_24h_deadline :
  workspace_scope -> at:float -> accepted_at:float -> model_metrics_24h_rest_expiry
(** Carry an admitted REST window's next expiry for this epoch, independently
    of metric cursor caching and bucket size. [Warmer_sampled_past_expiry]
    identifies an edge that is still due at [accepted_at]. A newly earlier
    edge wakes the warmer, including one moved into the future again. *)

val settle_model_metrics_24h_deadlines :
  workspace_scope -> now:float -> previous_warmer_deadline:float option -> bool
(** Record each successful warmer sample at [now]. Consume a crossed REST
    deadline or prior warmer deadline and return whether to publish one notice. *)

val workspace_config : server_state -> Workspace.config
(** Current workspace configuration. *)

val publication_recovery_availability_provider :
  server_state -> Keeper_publication_recovery_availability.provider
(** Return a stable live provider that reads the opaque process runtime state
    immediately before each publication Edit/Write effect. The five runtime
    states remain distinct; no unavailable state is collapsed to [Non_runtime]. *)

val workspace_scope_publication_recovery_snapshot :
  workspace_scope -> publication_recovery_runtime_snapshot
(** Perform no filesystem I/O and O(1) work. The projection reads only the
    registry's maintained aggregate health state; it never traverses discovery
    rows or demanded owners. *)

val publication_recovery_snapshot_to_health_yojson :
  publication_recovery_runtime_snapshot -> Yojson.Safe.t
(** Public-health projection. It exposes only typed aggregate counts and
    status categories. A failed discovery, invalid historical owner, or blocked
    exact owner is [degraded], never a global [blocked] gate. The maintained
    retryable lane-store failure count also degrades health without traversing
    owners. Owner identities, filesystem paths, exceptions, backtraces, and
    nested reconciliation evidence remain internal. *)

type workspace_switch_error =
  | Workspace_masc_root_mismatch of
      { runtime_root : string
      ; requested_root : string
      }

val workspace_switch_error_to_string : workspace_switch_error -> string

val validate_workspace_config :
  server_state -> Workspace.config -> (unit, workspace_switch_error) result
(** Pure process-root validation shared by workspace preparation and
    {!set_workspace_config}. *)

val set_workspace_config :
  server_state -> Workspace.config -> (unit, workspace_switch_error) result
(** Atomically replace only the active workspace projection. The requested
    {!Workspace.masc_dir} must exactly equal the process-fixed runtime
    root; a mismatch is typed and leaves the previous scope unchanged. This
    function performs no filesystem I/O. *)

module For_testing : sig
  type health_count_sum_observation =
    | Health_count_sum of int
    | Health_count_negative
    | Health_count_overflow

  val publication_recovery_health_count_sum
    :  int list
    -> health_count_sum_observation
  (** Deterministic invariant boundary for the aggregate health projection. *)

  val publication_recovery_identity_projection_failure_health
    :  exn
    -> Yojson.Safe.t
  (** Drive the production owner-identity projection settlement through an
      injected failure and return its public health projection. *)

  val publication_recovery_registry
    :  server_state
    -> Fs_compat.Publication_recovery.registry option
  (** Test-only exact registry access. Production Keeper callers must carry the
      live provider and may not snapshot the registry. *)

  val create_state : base_path:string -> server_state
  (** Non-runtime state. Every Eio handle and the publication registry are
      unavailable through their accessors, and publication recovery is the
      typed [Non_runtime] state. This constructor is isolated from the
      production bootstrap surface. *)

  type publication_recovery_runtime_observation =
    | Runtime_initializing
    | Runtime_available
    | Runtime_unavailable
    | Runtime_initialization_crashed
    | Runtime_non_runtime

  val publication_recovery_runtime_observation :
    server_state -> publication_recovery_runtime_observation

  val await_publication_recovery_initialization : server_state -> unit
  (** Await only the one registry-open settlement. Discovery and exact owner
      work are deliberately outside this test-only boundary. *)
end

exception Board_initialization_failed of Board_dispatch.initialization_error
(** Startup requested a workspace different from the retained Board store.
    No server state is returned and the existing Board binding is retained. *)

val create_state_eio :
  sw:Eio.Switch.t ->
  proc_mgr:Eio_unix.Process.mgr_ty Eio.Resource.t ->
  fs:Eio.Fs.dir_ty Eio.Path.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  mono_clock:Eio.Time.Mono.ty Eio.Resource.t ->
  net:Eio_context.eio_net ->
  base_path:string ->
  server_state
(** Production bootstrap.  Wires every Eio handle into
    [Some], starts the [Session] actor consumer, starts
    the {!Runtime_observation} actor, and installs the
    Subscriptions notification harness. Publication recovery publishes typed
    [Initializing] state before a single child yields, opens the process-lifetime
    registry, and performs child-name discovery. Exact owner
    inspection/reconciliation remains demand-driven by lane opening; startup
    performs no owner fan-out. The discovery implementation currently uses
    [Eio.Path.read_dir], whose in-fiber sort is proportional to directory size;
    this API therefore promises asynchronous state publication, not a bounded
    scheduler slice for arbitrarily large directories. *)

(** {1 SSE broadcast} *)

val set_sse_callback :
  server_state -> (Yojson.Safe.t -> unit) -> unit
(** Pins the SSE push callback (atomic, so cross-fiber
    visibility is safe). *)

val sse_broadcast : server_state -> Yojson.Safe.t -> unit
(** Pushes [notification] to every connected SSE client
    via {!set_sse_callback}'s installed callback.  No-op
    when no callback is installed. *)
