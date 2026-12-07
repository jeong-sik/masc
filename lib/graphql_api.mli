(** Graphql_api — GraphQL read endpoint for MASC Dashboard and TUI
    (RFC a-client-asks-by-name-and-the-shape-is-written-once, Stage 1).

    Exposes a single schema rooted at [Query] with Relay [Node] / [node(id:)],
    [planning : PlanningResult!], [goals : GoalsResult!],
    [keeperGroups : KeeperGroupsSnapshot!],
    [verificationRuns : VerificationRunsSnapshot!],
    [goalVerificationRuns : GoalVerificationRunsSnapshot!], and
    [runtimeObservables : RuntimeObservablesSnapshot!], built with closed-sum
    enums and unions (no payload-carrying enum types, no flat status strings).

    SDL output ({!sdl}) and pre-execution document validation
    ({!validate_document}) derive directly from the schema's own [__schema]
    introspection so [schema.graphql] and runtime validation cannot drift from
    the executable resolvers. *)

(** {1 Response shape} *)

type response_status = [ `OK | `Bad_request ]

type response = {
  status : response_status;
  body : string;
}

(** {1 Authorization table} *)

val field_permissions : (string * string * Masc_domain.permission) list
(** Declarative field- and node-type-level authorization table:
    [(parent_or_interface_name, field_or_member_name, required_permission)].
    Enforced via {!Auth_gate.holds} whenever a multi-account caller is bound,
    inheriting role permissions, RFC #57350 permission-set narrowing, and PAT
    effect-scope narrowing. *)

(** {1 Global Relay Node identifiers} *)

val encode_global_id : type_name:string -> string -> string
(** [encode_global_id ~type_name raw_id] returns Base64(["<type_name>:<raw_id>"]). *)

val decode_global_id : string -> (string * string) option
(** [decode_global_id encoded] decodes Base64(["<type_name>:<raw_id>"]) into
    [Some (type_name, raw_id)] when both parts are non-empty, else [None]. *)

(** {1 Runtime observables metric coverage} *)

val runtime_observable_served_metric_names : string list
(** Every [Otel_metric_store] store-cell name served by
    [Query.runtimeObservables]. Coverage tests assert that every sample the
    [Otel_runtime_observables] store writer lands appears here so a new sample
    family cannot ship invisible. *)

(** {1 Planning value cache} *)

val invalidate_planning_cache : ?base_path:string -> unit -> unit
(** Drop the cached domain planning snapshot for [base_path], or for every
    workspace when omitted. Called from
    [Server_dashboard_http_core_cache.invalidate_planning_projections] on Goal
    and Task mutations. *)

(** {1 Schema SDL & validation} *)

val max_query_depth : int
(** Maximum allowed selection nesting depth ([16]). *)

val sdl : unit -> string
(** Canonical GraphQL Schema Definition Language generated from the live
    schema's introspection metadata. Compared byte-for-byte against
    [schema.graphql] at the repository root by [test_graphql_api]. *)

val validate_document :
  ?allow_mutations:bool ->
  ?operation_name:string ->
  Graphql_parser.document ->
  (unit, string) result
(** Validate a parsed GraphQL document against the schema before execution:
    operation kind and name resolution, selection depth ceiling, fragment
    existence / acyclicity / type-condition compatibility, field existence on
    parent object or interface (even inside empty lists or unvisited union
    branches), leaf vs. composite selection sets, and known arguments on fields
    and directives ([@include], [@skip]). *)

(** {1 Request entry points} *)

val handle_query :
  config:Workspace.config ->
  ?caller:Auth_gate.authenticated ->
  ?allow_mutations:bool ->
  ?variables_json:Yojson.Safe.t ->
  ?operation_name:string ->
  query:string ->
  unit ->
  response
(** Execute a single GraphQL operation given already-extracted parameters (used
    by [GET /graphql?query=...] with [~allow_mutations:false] and by
    {!handle_request}). Never raises on malformed input or invalid queries. *)

val handle_request :
  config:Workspace.config ->
  ?caller:Auth_gate.authenticated ->
  string ->
  response
(** Parse a JSON HTTP POST body ([\{ "query": ..., "variables"?, "operationName"? \}])
    and dispatch to {!handle_query}. Rejects non-object [variables]. *)
