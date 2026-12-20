(** Tool dispatch. A registered route captures its tag, input schema and
    direct implementation in one registry read. A separate immutable snapshot
    owns the composition of pre-hooks, observers and telemetry. *)

(** Registered handlers are total for their exact registry key. Missing
    handlers are represented by the registry lookup performed by
    {!guarded_dispatch}, not by the handler result. *)
type handler = name:string -> args:Yojson.Safe.t -> Tool_result.result

type module_tag = Tool_tag_types.module_tag =
  | Mod_plan | Mod_operator
  | Mod_local_runtime
  | Mod_run
  | Mod_agent | Mod_task | Mod_state
  | Mod_control | Mod_agent_timeline | Mod_schedule | Mod_code_query | Mod_misc
  | Mod_wiki
  (* [Mod_external]: dispatched by a server-boundary handler in the
     composition root, not by a peer [Tool_*] module. The tool layer
     stays agnostic to which subsystem (e.g. keeper) actually handles it. *)
  | Mod_external
  | Mod_inline
  | Mod_keeper_task

(** {1 Registration} *)

type handler_binding = Registered of handler | Tag_dispatch

val publish : schema:Masc_domain.tool_schema -> tag:module_tag -> binding:handler_binding -> unit
(** Replace the entire route. Selecting [Tag_dispatch] drops a former direct
    implementation at the same name. *)

val refresh_schema : schema:Masc_domain.tool_schema -> default_tag:module_tag -> unit
(** Install the canonical inventory schema. Preserve a more specific tag
    and any installed direct implementation from the same registry read. *)

type route

(** A read-only view of a single immutable publication. Snapshot identity
    changes even when a tool replacement leaves both counts unchanged. *)
module Snapshot : sig
  type t
  val current : unit -> t
  val same : t -> t -> bool
  val initialized : t -> bool
  val resolve : t -> name:string -> (route, string) result
  (** Use this publication for both route selection and dependent policy reads. *)
  val lookup_tag : t -> string -> module_tag option
  val registered_names : t -> string list
  val handler_count : t -> int
  val has_handler : t -> string -> bool
  val metadata : t -> string -> Tool_catalog_entries.metadata option
  val catalog_names : t -> string list
end

val publish_spec :
  schema:Masc_domain.tool_schema -> tag:module_tag -> binding:handler_binding ->
  policy:(Tool_catalog_entries.metadata -> Tool_catalog_entries.metadata) ->
  (unit, string) result
(** Publish a route together with its catalog policy. The catalog supplies
    the mandatory permission even if [policy] changes it. [policy] is pure
    and may be called again when another publisher wins. *)

module For_testing : sig
  val register_metadata : string -> Tool_catalog_entries.metadata -> unit
end

val resolve : name:string -> (route, string) result
(** Resolve a tagged host call once. A handler alone cannot authorize a name. *)

val route_tag : route -> module_tag
val route_schema : route -> Yojson.Safe.t

val register : tool_name:string -> handler:handler -> unit
(** Register a single tool name to handler mapping. *)

(** {1 Dispatch} *)

val mint_token : name:string -> (Tool_token.t, string) Result.t
(** Mint a name token from the tagged routes. Internal direct dispatch
    selects its implementation and schema together when the call starts. *)

(** {2 Dispatch Hooks And Observers}

    Pre-hooks run before the handler; dispatch observers run after the
    outcome is known.

    Pre-hooks return a {!pre_hook_action}:
    - [Pass]: this hook has no opinion — continue to next hook.
    - [Proceed coerced_args]: replace args and continue (e.g. type coercion).
    - [Reject result]: short-circuit with an error result. *)

type pre_hook_action =
  | Pass
  | Proceed of Yojson.Safe.t
  | Reject of Tool_result.result

type schema_source =
  | Host_schema of Yojson.Safe.t option
  | External_schema of Yojson.Safe.t

type pre_hook =
  schema:schema_source -> name:string -> args:Yojson.Safe.t -> pre_hook_action
(** Every hook sees the schema selected for this call. [Host_schema None]
    records a missing declaration. It never triggers a second lookup.
    Exports preserve their worker-owned argument and marker semantics. *)

type dispatch_observer =
  Dispatch_outcome.t -> Tool_result.result option -> unit
(** Observer called after dispatch finalization.

    Receives the typed {!Dispatch_outcome.t} together with the
    handler-produced {!Tool_result.result} (when the [Handled] arm ran)
    once dispatch completes — regardless of which arm fired
    ([Handled] / [No_handler]).

    The optional [Tool_result.result] is [Some _] only on the [Handled]
    arm; other arms receive [None].  Observer-only ([unit] return) —
    cannot mutate the outcome. *)

val register_pre_hook : pre_hook -> unit

val register_dispatch_observer : dispatch_observer -> unit
(** Register a dispatch observer. See {!dispatch_observer} for the contract. *)

type observer_id

val register_identified_observer : dispatch_observer -> observer_id
(** Register an observer that can also receive a completion at its producer.
    The returned identity belongs only to this registration. *)

(** {2 Telemetry span wrapper (injected)} *)

type trace_id = string

type span_wrapper =
  ?force_new_trace_id:bool
  -> ?surface:string
  -> tool_name:string
  -> ((unit -> (trace_id * trace_id) option) -> Tool_result.result option * string)
  -> Tool_result.result option * string
(** Wrapper applied around the dispatch body in {!guarded_dispatch}. Mirrors the
    shape of [Tool_telemetry.with_span]: it opens a span, runs the body (which
    receives a trace-link thunk and returns [(result, outcome_label)]), and
    finalizes the metric with [outcome_label]. The default is the identity
    wrapper. *)

val set_span_wrapper : span_wrapper -> unit
(** Install the dispatch span wrapper. The composition root registers
    [Tool_telemetry.with_span] so this library (lib/tool/, [masc_tool_dispatch])
    does not code-depend on the Otel/Otel_metric_store telemetry stack — the compiler
    enforces "Tool is just Tool". See
    [Server_bootstrap_maintenance.start_background_maintenance]. *)

val clear_hooks : unit -> unit
(** Atomically reset pre-hooks, dispatch observers, and the span wrapper
    (back to identity). *)

val run_pre_hooks :
  schema:schema_source ->
  name:string -> args:Yojson.Safe.t -> Tool_result.result option * Yojson.Safe.t
(** Execute registered pre-hooks in order, threading coerced args.
    Returns [(Some rejection, _)] on short-circuit,
    or [(None, final_args)] when all hooks pass. *)

val run_dispatch_observers :
  ?already_observed_by:observer_id ->
  Dispatch_outcome.t -> Tool_result.result option -> unit
(** Execute registered observers against the typed outcome.
    For a handled completion delivered directly to one observer, pass that
    registration's identity to notify every other observer exactly as usual.
    Failures, deferred results and missing handlers always reach everyone.
    Invoked from [guarded_dispatch] for every
    arm with the optional handler {!Tool_result.result} ([Some _] on the
    [Handled] arm, [None] otherwise). *)

val guarded_dispatch
  :  token:Tool_token.t
  -> args:Yojson.Safe.t
  -> unit
  -> Tool_result.result option
(** Single dispatch entry with typed telemetry.

    Owns the injected span wrapper ({!set_span_wrapper}, registered with
    [Tool_telemetry.with_span] at the composition root), the pre-hook chain,
    handler lookup, exception capture, and observer
    fan-out. [None] means that the token has no directly registered handler. *)

val guarded_mcp_dispatch :
  route:route -> args:Yojson.Safe.t -> span_wrapper:span_wrapper ->
  before_arguments:(module_tag -> name:string -> start_time:Tool_timing.started ->
                    Tool_result.result option) ->
  handler:(module_tag -> start_time:Tool_timing.started -> args:Yojson.Safe.t ->
           Tool_result.result option) ->
  Tool_result.result option
(** The registered MCP endpoint checks whether this tag is available before
    reading arguments. A refusal still reaches the observers. An admitted
    call passes only prepared arguments to the tag implementation. The
    endpoint supplies its own tracing wrapper, including before server boot. *)

val guarded_keeper_dispatch :
  route:route -> args:Yojson.Safe.t ->
  before_handler:(name:string -> Tool_result.result option) ->
  tag_handler:handler -> Tool_result.result
(** Select a registered handler or the already resolved tag implementation.
    Both receive the output of the same host pre-hooks, inside one span.
    A refusal from [before_handler] after preparation stops either handler.
    The outer Keeper bridge notifies dispatch observers for every result.
    This inner call must not deliver another observation.
    A missing result from a span wrapper is an error and cannot cause replay. *)

val guarded_external_dispatch :
  name:string -> schema:Yojson.Safe.t -> args:Yojson.Safe.t ->
  handler:handler -> unit -> Tool_result.result
(** Run a resolved external MCP handler through the same hook snapshot, span,
    argument rewriting, exception capture and observers as registry dispatch.
    Does not register or authorize an export. The caller must resolve/authenticate
    its live export and the handler must recheck its execution ownership. The
    supplied schema belongs to that exact export, never the global registry. *)

(** {1 Introspection} *)

val registered_count : unit -> int
(** Number of direct implementations, including handler-only registrations. *)

val is_registered : string -> bool
(** Check whether a direct implementation exists. *)

val register_module_tag : schemas:Masc_domain.tool_schema list -> tag:module_tag -> unit
(** Register tool names from a schema list with a module tag. *)

val lookup_tag : string -> module_tag option
(** Look up the module tag for a tool name. *)

val lookup_schema : string -> Yojson.Safe.t option
(** Look up the current declaration for a new call. *)

val tag_registry_count : unit -> int
(** Number of entries in the tag registry. *)

val mark_tag_registry_initialized : unit -> unit
val is_tag_registry_initialized : unit -> bool

(** {1 Registry Enumeration} *)

val all_registered_names : unit -> string list
(** Every tool name registered in the tag registry. Handler-only
    registrations have no tag entry, so they never appear here. Iteration
    order is unspecified. *)
