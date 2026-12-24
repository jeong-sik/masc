(** What the server runs with now: the loaded runtimes, lanes and assignments, and how a route or a Keeper resolves to a runtime. *)

open Runtime_config_error
open Runtime_instance

(** {1 Lazy default runtime singleton}

    Initialized once at startup via {!init_default}.  All consumer
    code that previously resolved a runtime name now calls
    {!get_default_runtime_id} instead. *)

val init_default : config_path:string -> (unit, string) result
(** Parse, validate and populate the singletons. It refuses a file that names an
    account, a step or a job that cannot run. A server comes up past those
    ({!init_default_degraded_observation}). *)

val init_default_degraded_observation : Runtime_config_projection.config_observation -> (unit, string) result
(** Server bootstrap entry point. The server goes past the accounts, the steps
    and the jobs that cannot run, and {!startup_report_to_yojson} names them.
    What the rest of the file cannot do without is refused.

    It reads one immutable source observation, so Runtime and sibling consumers
    use the same exact bytes without a second filesystem read. *)

val init_default_degraded_report : config_path:string -> (unit, string) result
(** {!init_default_degraded_observation} of a file it reads itself. Tests start
    with it. *)

val exact_output_runtime_observations :
  t list ->
  (string * Runtime_exact_output_registry.runtime_observation) list
(** Frozen observations for CLI slots and the HTTP targets built from
    these runtimes. *)

val publish_exact_output_registry :
  ?runtime_observations:(string * Runtime_exact_output_registry.runtime_observation) list ->
  ?required_lane_ids:string list ->
  ?excused_lane_ids:string list ->
  cli_runtime_ids:string list ->
  lanes:Runtime_schema.exact_output_lane_decl list ->
  Agent_core.Exact_output.resolver_snapshot ->
  (Runtime_exact_output_registry.t, string) result
(** Publish one immutable AGENT_CORE resolver-and-lane snapshot and return that exact
    publication. [required_lane_ids] must each retain an admitted slot, less
    [excused_lane_ids] (the lanes left empty by gaps or turned-off
    slots); that validation happens
    before the global publication changes. *)

val is_multi_account : unit -> bool
(** Whether {!Runtime_account_access} published multi-account mode. In
    multi-account mode, Keeper/Runtime lookup reads the person side-table and
    authorization log rather than operator runtime tables or default routes. *)

val get_default_runtime : unit -> t option

val get_runtimes : unit -> t list

val host_admission_capacity : Llm_provider.Provider_config.Admission_account.t -> int option
(** The concurrency cap of a named host account in the currently published
    configuration. Inactive, uncapped and person-owned bindings provide no cap.
    Reads one immutable catalogue snapshot, including during hot reload. *)

val catalogue_revision : unit -> int
(** Monotonic revision of the published runtime catalogue. *)

val await_catalogue_change : after:int -> int
(** Wait for a publication newer than [after], without polling. A publication
    that precedes the wait is returned immediately. *)

val config_text_revision : unit -> int
(** Monotonic revision of the runtime.toml text this process committed. It
    moves when a committed text becomes visible on disk, a failure after the
    rename included, and not on catalogue publications that write no text. *)

val await_config_text_change : after:int -> int
(** Wait for a committed text newer than [after], without polling. One that
    precedes the wait is returned immediately. *)

val get_default_route_and_runtimes : unit -> string option * t option * t list
(** The configured default route, its entry runtime and the runtime list from
    one read of the loaded state. [None] means no default is initialized, or
    the process is in multi-account mode where default fallback is disabled. *)

val get_runtime_ids : unit -> string list

val exact_output_registry_stale : unit -> Runtime_config_projection.exact_output_registry_stale option
(** [Some] from a config commit that kept the exact-output registry until a
    commit replaces it, leaves none published, or boot publishes one. The
    startup report lists it as [exact_output_registry_stale] and names
    [exact_output_registry_stale] in its reasons. *)

val exact_slot_degradation : unit -> exact_slot_degradation
(** The gaps of the loaded file and the lanes they empty. *)

val exact_slot_body_deadline_gaps : unit -> exact_slot_body_deadline_gap list
(** The exact slots the loaded file declares on a provider without
    [exact-body-timeout-s], computed when the file was loaded. Boot does not
    refuse the file for them; the exact-output registry leaves them out. *)

val steps_passed_over : unit -> Runtime_config_error.order_refusal list
(** What the loaded file asks for and the turns and jobs of this server go past:
    the steps its catalog says cannot run, and the tables of services nobody
    knows. The steps of a job that is off are not here. *)

val accounts_passed_over : unit -> Runtime_account_admission.at_fault list
(** The accounts of the loaded file something is wrong with. A turn goes past one
    that nothing can call, and the jobs go past every one. The runtimes of one
    that is called are in {!get_runtimes}. *)

val startup_report_to_yojson : unit -> Yojson.Safe.t
(** The one startup report health, the runtime inventory and the dashboard
    read. Exact slots without a body deadline, the accounts and the steps the
    server goes past and the service tables nobody reads each make it
    [degraded]; the gaps, the lanes they empty, the accounts, the steps and the
    tables are listed in every shape, and
    [status_reasons]/[operator_action_reasons] name every cause present. An
    account at fault that nobody calls is listed with [called = false] and is no
    cause. *)

val jobs : unit -> Runtime_schema.exact_output_lane_decl list
(** The internal jobs of the loaded file. A job does not call the runtimes of a
    step whose model cannot do it. *)

val called_by_jobs : Runtime_schema.config -> (string * string list) list
(** The same for settings nobody runs yet: each job by its
    {!Runtime_schema.exact_lane_key}, with the runtimes a server that comes up
    on them can call for it. *)

val runtimes_and_media : unit -> t list * Runtime_schema.media_overrides
(** Atomically consistent snapshot of configured runtimes plus optional
    [\[runtime.media\]] overrides. *)

val declared_runtimes_and_media : unit -> t list * Runtime_schema.media_overrides
(** {!runtimes_and_media}, with the runtimes this server goes without because
    nothing can call their account. It is for saying why nobody does what the
    file declares; {!Runtime_credential_state.why_not_callable} has the reason. *)

val runtime_id_for_keeper : string -> string option
(** [runtime_id_for_keeper keeper_name] is the route [keeper_name] is assigned.
    In single-user mode it reads [\[runtime.assignments\]] in runtime.toml —
    the name of an order — or [None] when no explicit assignment exists (caller
    falls back to {!get_default_route}).
    In multi-account mode it reads {!Authz_keeper_state.find_by_engine_name} for
    [keeper_name] and returns its explicitly assigned Runtime id, or [None] when
    the authorization zone is uncertain, no such Keeper exists, or the Keeper
    has no assigned Runtime (never falling back to operator defaults). It is a
    routing label, not necessarily a materialized binding: pass it to
    {!resolve_assignment} to walk the lane, or to
    {!entry_runtime_id_of_route} for the binding the turn opens first. The id
    is opaque (only the AGENT_CORE adapter parses it). Keeper-to-runtime
    assignment is not sourced from keeper TOML. *)

val keeper_assignments : unit -> (string * string) list
(** The [keeper_name -> order] rows of [\[runtime.assignments\]] that have an
    effect: a row naming a person's Keeper is left out. The list is validated
    during {!init_default}.
    Dashboard/operator surfaces use this to expose assignment blast radius
    without parsing TOML independently. *)

type dashboard_runtime_resolved_snapshot =
  { rs_default_route : string option
  ; rs_default_runtime : t option
  ; rs_runtimes : t list
  ; rs_assignments : (string * string) list
  ; rs_lanes : Runtime_lane.t list
  ; rs_config_path : string option
  ; rs_source : (Runtime_config_projection.config_source_revision * Runtime_schema.config) option
      (** The configuration as the file writes it, with the revision of the
          text it was read from. [None] before one is loaded. *)
  ; rs_order_refusals : Runtime_config_error.order_refusal list
      (** {!steps_passed_over}, and what would keep a job that is off from
          running. *)
  ; rs_resolve_assignment : string -> [ `Lane of Runtime_lane.t | `Missing ]
  }

val dashboard_runtime_resolved_snapshot : unit -> dashboard_runtime_resolved_snapshot
(** All routing fields and assignment resolution from one loaded-state read. *)

type keeper_dispatch_snapshot
(** Effective route, the candidates the Keeper's walk calls (spare ones
    included for an operator Keeper) and their frozen dispatch identities
    from one loaded-state read. Unrelated config edits do not change it. *)

val keeper_dispatch_snapshot : keeper_name:string -> keeper_dispatch_snapshot

val same_keeper_dispatch :
  keeper_dispatch_snapshot -> keeper_dispatch_snapshot -> bool
(** Unchanged bindings retain their candidate cells across catalog reloads.
    A reassignment, lane edit, removal or binding replacement differs. *)

val media_overrides : unit -> Runtime_schema.media_overrides
(** Optional [\[runtime.media\]] overrides ([vision_reader], [image_generator]).
    When unset, vision reading and image generation derive automatically from
    configured runtimes' capabilities. *)

val lanes : unit -> Runtime_lane.t list
(** The orders of the file, each as the runtimes it calls, validated at load. *)

val browser_configuration : unit -> Browser_configuration.t option
(** Published Browser configuration. [None] means the runtime configuration
    is unavailable. Activity follows this snapshot immediately; backend paths
    are consumed when the server installs its executors. *)

val machine_configuration : unit -> Machine_configuration.t option
(** Activity from the same atomic published configuration as Runtime. [None]
    means no valid configuration is currently published. *)

val media_reader_declarations : unit -> Runtime_schema.media_reader_decl list option

(** The parsed configuration that {!set_loaded} materialized the active runtime
    table from, carried in the same atomic loaded state. [None] before boot
    publishes a runtime configuration or after {!enter_setup_required}. *)
val source_config : unit -> Runtime_schema.config option

val turned_off_ids : unit -> string list
(** The bindings the loaded file declares and turns off ([enabled = false]
    on the binding or its provider), the ones of the steps this server came up
    past, and the ones of {!accounts_passed_over}, from the same loaded state as
    {!get_runtimes}. An exact-lane slot naming one is dropped, not refused
    (RFC exact-lane-walks-one-slot-list §3.2 Q5). Boot and the deployment
    preflight judge the loaded file with these; a save preview judges its
    own text's set instead. *)

(** The immutable declaration list from the same atomic loaded state.
    [None] means no configuration is published; [Some []] is a valid published
    configuration with no media reader declarations. A returned list remains
    that exact snapshot after reload or restore. Declaration order is preserved
    and does not select a reader, confer priority, or probe an executable. *)

(** [\[keeper_readers\] operator_keepers] of {!source_config}: who reads an
    Operator Keeper's private records besides an Admin session (RFC
    keeper-events-reach-their-readers D6). [None] while no configuration is
    published; a reader treats that as no one besides an Admin session. *)
val operator_keeper_readers : unit -> Runtime_keeper_readers.operator_keepers option

val lsp_servers : unit -> Lsp_process_manager.language -> string * string list
(** [\[lsp.servers\]] applied over the client's own table: the command that
    starts a language's server, the operator's where one was written for that
    language. Pass it as [~servers] to the language-server pool and spawn. *)

val resolve_assignment : string -> [ `Lane of Runtime_lane.t | `Missing ]
(** Resolve the route of a turn to a lane: the name of an order, or the id of
    the runtime that answers a turn already under way, which comes to a lane
    holding that runtime alone. An order of that name is taken first.
    In multi-account mode, IDs registered as person runtimes resolve ONLY via
    the person side-table (never falling back to the host table); non-person
    IDs resolve via host lanes/runtimes. *)

module Routing : sig
  type snapshot

  val capture : unit -> snapshot
  val resolve_assignment : snapshot -> string -> [ `Lane of Runtime_lane.t | `Missing ]
  val get_runtime_by_id : snapshot -> string -> t option
end
(** One publication of runtime.toml for a route and all the bindings
    inspected while shaping its prompt. Account authorization is still
    checked on each lookup. A deferred walk already has concrete ids. *)

val resolve_assignment_for_keeper :
  keeper_name:string -> string -> [ `Lane of Runtime_lane.t | `Missing ]
(** Owner-scoped assignment resolution: in multi-account mode, a Person Keeper
    resolves ONLY person runtimes (never host lanes), an Operator Keeper
    resolves ONLY host lanes/runtimes (never person runtimes), and unregistered
    keepers or uncertain zones return [`Missing]. That never selects the default
    in place of the requested runtime. *)

(** Whether a walk goes on into [\[runtime\].spare] after its assignment's
    candidates. Only an operator Keeper's turn does; a person's Keeper turn, a
    guest's turn of one, a fork or patch walk, a one-shot walk and Lane Add-on
    sampling keep to their assignment. *)
type spill =
  | Own_assignment_only
  | Operator_keeper_spill
[@@deriving eq]

(** [Operator_keeper_spill] exactly for a Keeper
    {!Runtime_account_access.engine_keeper_admission} admits as a registered
    operator Keeper: the Keepers whose turns walk as operator turns. *)
val spill_of_keeper : keeper_name:string -> spill

(** The candidates a walk of [lane] may call. With [Operator_keeper_spill] and
    a spare lane loaded, the spare lane's candidates follow the lane's when the
    host table binds them, their context window is known and at least the
    smallest window the lane's candidates know, and no person registered them.
    Otherwise, or while the authorization zone cannot say who registered what,
    the lane's alone. *)
val lane_walk : ?keeper_name:string -> spill:spill -> Runtime_lane.t -> Runtime_lane.walk

val entry_runtime_id_of_route : ?keeper_name:string -> string -> string option
(** The concrete binding id a route opens first: the entry candidate of the
    order, or the runtime itself for a route that is one's id. [None] when it is
    neither. Callers needing a materialized runtime resolve the
    route here first — {!get_runtime_by_id} knows nothing about lanes and
    answers [None] for a lane name. *)

val get_runtime_by_id : string -> t option
(** [get_runtime_by_id id] is the materialized runtime whose binding-key id
    ["provider.model"] equals [id], or [None] if that runtime is not active.
    {!resolve_assignment} distinguishes a catalog-unavailable configured ID
    from an unknown ID. Used by the keeper turn driver to dispatch to the requested runtime (a
    keeper's runtime assignment or the default); [None] makes the driver
    fail fast rather than silently substituting the default. *)

val temperature_of_runtime_id : string -> float option
(** {!Runtime_instance.temperature_of_runtime} of the runtime with that id, and
    [None] for an id that is not configured. A Keeper turn sends it, and its
    own default ([turn] temperature) when there is none. *)

val reasoning_effort_of_runtime_id : string -> Llm_provider.Reasoning_effort.t option
(** Per-model [reasoning-effort] from runtime.toml, or [None] when unset or
    the runtime id is unknown. Consumed by
    {!Runtime_inference.resolve_reasoning_effort}. *)

val context_rollover_threshold_of_runtime_id : string -> float option

val tail_window_messages_of_runtime_id : string -> int option

val compaction_keep_ratio_of_runtime_id : string -> float option

val agent_compaction_threshold_of_runtime_id : string -> float option
(** Per-model [agent-compaction-threshold] from runtime.toml, or [None] when
    unset or the runtime id is unknown. The ACP Keeper passes it, times the
    lane's limit, to the host it starts. *)

val quota_scope_of_runtime_id : string -> Runtime_quota_window.scope option
(** Non-secret quota-scope identity of the runtime's provider
    ({!Runtime_quota_window.scope_of_credential}): rows sharing one
    credential account share one scope, so an exhausted window recorded on
    one row demotes every sibling backed by the same account. [None] when
    the runtime id is unknown. Consumed by
    {!Runtime_quota_window.demote_order} and the matching note site. *)

val top_p_of_runtime_id : string -> float option
(** Request [top_p] from the materialized AGENT_CORE provider config for runtime [id],
    or [None] when the runtime is not configured or no explicit value is
    declared.  This projects the Provider_config SSOT used for dispatch. *)

(** Request [top_k] from the materialized AGENT_CORE provider config for runtime [id],
    or [None] when absent. *)

(** Request [min_p] from the materialized AGENT_CORE provider config for runtime [id],
    or [None] when absent. *)

val pricing_of_runtime_id : string -> float option * float option
(** [(price_input, price_output)] per-million-token USD rates declared on the
    runtime [id] binding in runtime.toml, or [(None, None)] when the runtime is
    not configured or the operator left the rates unset.  Consumed by the
    turn-record writer so the dashboard renders actual cost or
    absence rather than a fabricated Claude default. *)

val get_default_route : unit -> string
(** [\[runtime\].default] as the file writes it: the name of an order. A keeper
    with no assignment is routed by this, resolved through
    {!resolve_assignment} like any assignment. {!get_default_runtime_id} answers
    with the runtime that order enters on. Raises when no runtime is loaded, like
    {!get_default_runtime_id}, or in multi-account mode where default-route
    fallback is disabled. *)

val get_default_runtime_id : unit -> string
(** The runtime binding where the current default route enters: the route
    itself may be a lane name, which {!get_default_route} returns instead.
    @raise Failure if {!init_default} has not run or in multi-account mode. No
    silent fallback: an unresolved default is a startup-ordering bug, not a
    recoverable condition. Callers must invoke this at runtime, never as a
    module-level [let] binding (would crash config-less test binaries). *)

val enter_setup_required : reason:Runtime_startup_state.reason -> unit -> unit
(** Clear model dispatch state after startup configuration failure. Owner and
    workspace readiness are managed independently by server bootstrap. *)

val skills_table : string

val exact_output_registry_stale_ref : Runtime_config_projection.exact_output_registry_stale option Atomic.t
(** What {!exact_output_registry_stale} reads. {!Runtime_exact_output_publication}
    sets it for each commit, under the config write lock, and
    {!publish_exact_output_registry} clears it. *)

module Admission_accounts : Map.S with type key = string

module Person_bindings :
  Map.S with type key = Authz_types.Provider_account_id.t * Authz_types.Runtime_id.t

type person_runtime_entry =
  { integration_id : Authz_types.Integration_id.t
  ; version : int
  ; runtime : t
  }

(** The loaded runtime cache is read from arbitrary call sites, including worker
    domains spawned by the executor pool. Keep all derived runtime.toml values in
    one immutable record behind one [Atomic.t] so readers never observe a torn
    refresh or test restore. *)
type loaded_state =
  { default_runtime : t option
  ; default_route : string option
        (* [\[runtime\].default] as the file writes it: the name of an order.
           It is the route a keeper with no assignment is resolved by, and
           [default_runtime] is the runtime that order enters on. *)
  ; spare_lane_id : string option
        (* [\[runtime\].spare] as the file writes it, checked to name an order.
           It is read through [lanes], so the spare walks the order as it is
           loaded. *)
  ; runtimes : t Runtime_declaration_index.t
  ; host_admission_caps : int Admission_accounts.t
  ; keeper_assignments : (string * string) Runtime_declaration_index.t
  ; media : Runtime_schema.media_overrides
  ; lanes : Runtime_lane.t Runtime_declaration_index.t
  ; browser : Browser_configuration.t option
  ; machines : Machine_configuration.t option
  ; media_readers : Runtime_schema.media_reader_decl list option
  ; lsp_servers : (string * (string * string list)) list
  ; config_path : string option
  ; source : (Runtime_config_projection.config_source_revision * Runtime_schema.config) option
        (* The configuration as the file writes it, with the revision of the
           text it was read from. *)
  ; source_config_version : int
  ; person_bindings : person_runtime_entry Person_bindings.t Atomic.t
    (* At most one published binding per personal account and runtime.
       Consecutive configurations share this index so even a first
       materialization finishing across reload can share its observation.
       Only an exact binding match can donate one. *)
  ; materialized : person_runtime_entry Person_bindings.t Atomic.t
    (* Only this generation writes this map. Late first lookups keep their
       materialized result even after a newer binding owns [person_bindings]. *)
  ; exact_slots : exact_slot_degradation
        (* Exact slots this file declares on a provider without
           [exact-body-timeout-s], and the lanes they empty. Boot keeps them
           here instead of refusing the file; the exact-output registry
           leaves them out and the startup report names them. *)
  ; turned_off_ids : string list
        (* [materialized_config.turned_off_ids] of the loaded text. *)
  ; order_refusals : order_refusal list
        (* [materialized_config.order_refusals] of the loaded text. *)
  ; account_faults : Runtime_account_admission.at_fault list
        (* [materialized_config.account_faults] of the loaded text. *)
  ; unread : t list
        (* [materialized_config.unread] of the loaded text. *)
  ; jobs : Runtime_schema.exact_output_lane_decl list
  }

val publish_loaded_state : loaded_state -> unit
(** Replaces the runtimes, orders and settings that this process serves, and
    wakes those who wait for a change. {!set_loaded} and a test that restores
    its snapshot call it. *)

val note_config_text_visible : unit -> unit

val set_loaded :
  observation:Runtime_config_projection.config_observation ->
  exact_output_lane_decls:Runtime_schema.exact_output_lane_decl list ->
  Runtime_config_load.materialized_config -> unit
(** Makes one loaded runtime.toml text the one this process serves. Boot calls
    it, and {!Runtime_config_commit} once the replaced file is visible, under
    the config write lock. *)

val binding_observations : include_http:bool -> Runtime_instance.t list -> (string * Runtime_exact_output_registry.runtime_observation) list

val runtime_state : unit -> loaded_state
