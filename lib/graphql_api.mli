(** Graphql_api — GraphQL endpoint for MASC Dashboard and TUI
    (RFC a-client-asks-by-name-and-the-shape-is-written-once).

    Exposes a single schema rooted at [Query] (Relay [Node] / [node(id:)],
    [planning : PlanningResult!], [goals : GoalsResult!],
    [keeperGroups : KeeperGroupsSnapshot!],
    [verificationRuns : VerificationRunsSnapshot!],
    [goalVerificationRuns : GoalVerificationRunsSnapshot!],
    [runtimeObservables : RuntimeObservablesSnapshot!],
    [mcpClients : McpClientsSnapshot!],
    [cacheStats : DashboardCacheStats!],
    [runtimeDefaults : RuntimeDefaultsSnapshot!],
    [taskLoop(window: TaskLoopWindow!) : TaskLoopResult!],
    [harnessHealth(since: String, until: String) : HarnessHealthSnapshot!],
    [tasks : TasksResult!], and [patchbay : PatchbaySnapshot!]) and [Mutation]
    ([saveWikiPage], [savePatch], [deletePatch], [saveKeeperGroup], [deleteKeeperGroup],
    [setKeeperGroup], [changeSharedStorageGrant], [changeSharedStorageAddonGrant],
    [registerSharedStoragePreset], [removeSharedStorage]), built with closed-sum enums and unions (no
    payload-carrying enum types, no flat status strings). Mutations are
    rejected whenever [~allow_mutations:false] (GET requests).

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

type preencoded_response = {
  body : string;
  etag : string;
  digest : Digest.t;
}
(** Pre-serialized JSON response together with its content digest and weak ETag,
    returned on hits (and fresh cacheable fills) of the generation-stamped
    response fast path so HTTP handlers can validate [If-None-Match] or select
    a cached compressed representation without re-serializing or re-hashing. *)

type http_payload =
  | Response_json of Yojson.Basic.t
  | Response_error_body of string
  | Response_preencoded of preencoded_response

type http_response = {
  http_status : response_status;
  http_payload : http_payload;
  has_data : bool;
  has_errors : bool;
}

(** {1 Dashboard cache stats snapshot} *)

type cache_ready_state = Cache_stats_types.cache_ready_state =
  | Cache_fresh
  | Cache_stale
  | Cache_expired

type cache_entry_stat = Cache_stats_types.cache_entry_stat =
  | Cache_ready_entry of {
      key : string;
      state : cache_ready_state;
      ttl_remaining_ms : int;
      stale_remaining_ms : int;
    }
  | Cache_computing_entry of {
      key : string;
      computing_for_ms : int;
      has_stale_fallback : bool;
    }

type cache_stats_snapshot = Cache_stats_types.cache_stats_snapshot = {
  entries : int;
  fresh : int;
  stale : int;
  expired : int;
  computing : int;
  max_entries : int;
  hits_total : int;
  misses_total : int;
  hit_ratio : float;
  timeout_circuit_open : int;
  timeout_circuit_tracked : int;
  entries_truncated_to : int;
  entry_details : cache_entry_stat list;
}

(** {1 Authorization table} *)

(** Who may enter a field. *)
type field_gate =
  | Any_caller
      (** Every caller the route signed in. [Query.node] uses it: the Node
          type an id names makes the check its root field makes. *)
  | Holds of Masc_domain.permission
      (** The caller holds the permission ({!Auth_gate.holds}), inheriting role
          permissions, RFC #57350 permission-set narrowing, and PAT
          effect-scope narrowing. *)
  | Owns_provider
      (** The caller manages providers of their own
          ({!Auth_gate.owns_provider}): a human [Admin] or [Worker], whose PAT
          scope allows it. A [Player] and a service own none, and hold
          [CanReadState] all the same. *)
  | Owns_keeper
      (** The caller manages Keepers of their own ({!Auth_gate.owns_keeper}):
          a human [Admin] or [Worker], whose PAT scope allows it. A [Player]
          and a service own none, and hold [CanReadState] all the same. *)

val field_permissions : (string * string * field_gate) list
(** Declarative field-level authorization table:
    [(parent_name, field_name, gate)]. Enforced on the caller every request
    names. *)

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

val invalidate_harness_health_cache : ?base_path:string -> unit -> unit
(** Drop cached domain harness-health snapshots for [base_path], or for every
    workspace when omitted. Called from
    [Server_runtime_bootstrap] via {!Eval_calibration.install_written_observer}
    when verdict or human-label records are appended. *)

val invalidate_workspace_memory_cache : ?base_path:string -> unit -> unit
(** Drop cached workspace-memory ledger and context snapshots for [base_path],
    or for every workspace when omitted. Called from
    [Server_memory_health_broadcast] when Keeper memory stores or the world
    memory ledger change. *)

(** {1 Schema SDL & validation} *)

val max_query_depth : int
(** Maximum allowed field nesting depth ([16]). Inline fragments and
    fragment spreads are transparent and do not count toward it. *)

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

val with_lane_cover_generator_for_test :
  is_available:(unit -> bool) ->
  generate:(base_path:string -> prompt:string -> (string * string, string) result) ->
  (unit -> 'a) ->
  'a
(** Temporarily override the Patchbay lane cover image generator for offline
    tests, restoring the previous override via [Fun.protect]. *)

(** {1 Usage for Hive}

    Layer 3 of RFC the-registry-knows-who-reads-each-field (§3.4). *)

type usage_observation
(** What one request already holds once its response is decided: the
    query's text, operation name, names of the set variables, the client the
    headers name, time, duration and error count. Not the parsed document, which can take many times the
    bytes of its text. *)

val usage_query : usage_observation -> string
(** The document text it holds. Requests with the same text share the
    validation cache's copy while the document stays cached. *)

val usage_weight : usage_observation -> int
(** The bytes of text it holds: the document, the operation name, the names
    of the set variables, the document id, and the client's name and version. A buffer of
    observations is bounded by the sum. *)

val install_usage_sink : client_max_bytes:int -> (usage_observation -> unit) -> unit
(** From now on every request that passes parsing and validation hands one
    observation to the sink. The sink must only queue it. Without a sink no
    request does usage work. [client_max_bytes] bounds the client
    {!usage_client_of_headers} reads. *)

val remove_usage_sink : unit -> unit

val usage_client_of_headers :
  (string -> string option) -> Graphql_hive_usage_report.client option
(** The client a request's headers name
    ({!Graphql_hive_usage_report.client_of_headers}), bounded by the sink's
    [client_max_bytes]. [None] while no sink is installed. *)

val usage_entries : unit -> Graphql_hive_usage_entries.t
(** A map entry cache with the document validation cache's bounds, over
    this server's schema. It logs a problem when it computes one. *)

val usage_record :
  Graphql_hive_usage_entries.t -> usage_observation -> Graphql_hive_usage_report.record option
(** Parses the text, counts coordinates and normalizes, through the cache.
    [None] when the observation makes no record (already logged). Run it off
    the request path. *)

val handle_query :
  config:Workspace.config ->
  caller:Auth_gate.authenticated ->
  ?read_cache_stats:(unit -> cache_stats_snapshot) ->
  ?keeper_costs:(window_minutes:int -> (Keeper_cost_view.t, string) result) ->
  ?runtime_probe:(force:bool -> Runtime_probe_view.envelope) ->
  ?tool_series:
    (since_hours:float ->
     width:Tool_metrics_series.width ->
     ?utc_offset_min:int ->
     ?tool_name:string ->
     unit ->
     (Tool_metrics_series.t, string) result) ->
  ?models_metrics:
    (window_minutes:int ->
     bucket_minutes:int ->
     (Model_inference_metrics.aggregate, string) result) ->
  ?reads_keeper:(string -> bool) ->
  ?keeper_turn_census:
    (Workspace.config ->
     (Server_keeper_waiting_inventory.turns_waiting_typed, string) result) ->
  ?board_reader:Masc_board_handlers.Board_access.reader ->
  ?reads_attachment:(Attachment_store.t -> Attachment_store.meta -> bool) ->
  ?authz_state:Authz_state.t ->
  ?observer_instance_id:string ->
  ?allow_mutations:bool ->
  ?variables_json:Yojson.Safe.t ->
  ?operation_name:string ->
  query:string ->
  unit ->
  response
(** Execute a single GraphQL operation given already-extracted parameters (used
    by [GET /graphql?query=...] with [~allow_mutations:false] and by
    {!handle_request}). Never raises on malformed input or invalid queries.
    [caller] is the caller the auth gate admitted. Every field permission
    and every Patchbay read and write is judged against it.
    When [read_cache_stats] is omitted, queries selecting [Query.cacheStats]
    fail closed with a GraphQL error. [keeper_costs] reads the cost window for
    a window in minutes and refuses one outside its range; when it is omitted,
    queries selecting [Query.keeperCosts] fail closed with a GraphQL error.
    [runtime_probe] reads the runtime reachability probe the server's probe loop
    last found; [~force:true] asks the loop for a new probe and still answers
    the value it has. When it is omitted, queries selecting [Query.runtimeProbe]
    fail closed with a GraphQL error.
    [tool_series] reads the tool-call series for the last [since_hours] hours
    in buckets of [width], optionally shifted to [utc_offset_min] (default 0)
    and filtered to [tool_name], and refuses a window or filter it cannot
    build; when it is omitted, queries selecting [Query.toolSeries] fail closed
    with a GraphQL error.
    [models_metrics] reads the per-model inference metrics for the last
    [window_minutes] minutes in buckets of [bucket_minutes] and refuses a
    window or bucket it cannot build; when it is omitted, queries selecting
    [Query.modelsMetrics] fail closed with a GraphQL error.
    [reads_keeper keeper] says whether the
    caller may read that Keeper's private records. When it is omitted, queries
    selecting [Query.keeperToolApprovals], [Query.keeperIdentityConnections],
    [Query.keeperAddonSubscriptions], [Query.sharedStorageCandidates],
    [Mutation.changeSharedStorageGrant] or a [KeeperToolApproval] node fail
    closed with a GraphQL error. [Query.sharedStorage] still answers saved
    grants to an administrator, with every Keeper identity unverified.
    [Query.sharedStorageAddons], [Query.sharedStoragePresets],
    [Mutation.changeSharedStorageAddonGrant],
    [Mutation.registerSharedStoragePreset] and [Mutation.removeSharedStorage]
    operate on workspace installations and server-approved host presets
    independently of Keepers.
    [keeper_turn_census] reads the Keeper census with waiting summaries that
    [Query.keeperTurns] and [Keeper.activeTurn] answer from; it defaults to
    {!Server_keeper_waiting_inventory.keeper_turns_by_name}.
    [board_reader] is the caller's Board reader;
    when it is omitted, queries selecting [Query.boardHearths],
    [Query.boardSubBoards], [Query.boardPost], or [Query.boardPosts] fail
    closed with a GraphQL error.
    [reads_attachment] says whether the caller may read a stored attachment;
    when it is omitted, [node(id:)] of an [Attachment] fails closed with a
    GraphQL error.
    [authz_state] is the authorization state the request was judged against:
    when it is omitted, queries selecting [Query.personalKeepers] or
    [Query.providerAccounts] fail closed with a GraphQL error, and
    [Query.dashboardGate] sends no original input.
    [observer_instance_id] identifies the captured workspace scope instance
    ([Server_observer_scope.instance_id]); it defaults to
    {!Build_identity.runtime_instance_id} when omitted. *)

(** RFC the-registry-knows-who-reads-each-field §3.5 「받기」: the document a
    request names, by its text or by a persisted document id. *)
type request_document = Query_text of string | Document_id of string

val request_document :
  query:string option ->
  document_id:string option ->
  (request_document, http_response) result option
(** [None] when the request names neither; a 400 when it names both. *)

val document_query :
  find_document:(string -> (string, Dashboard_graphql_documents.lookup_error) result) ->
  request_document ->
  (string, http_response) result
(** The text to run. An id [find_document] does not answer is a 400 whose
    error has [extensions.code] [UNKNOWN_DOCUMENT], or
    [DOCUMENTS_UNAVAILABLE] when the server has no usable document file;
    nothing runs. *)

val document_id_of : request_document -> string option
(** The id, when the request named its document by one. *)

val handle_query_http :
  config:Workspace.config ->
  caller:Auth_gate.authenticated ->
  ?read_cache_stats:(unit -> cache_stats_snapshot) ->
  ?keeper_costs:(window_minutes:int -> (Keeper_cost_view.t, string) result) ->
  ?runtime_probe:(force:bool -> Runtime_probe_view.envelope) ->
  ?tool_series:
    (since_hours:float ->
     width:Tool_metrics_series.width ->
     ?utc_offset_min:int ->
     ?tool_name:string ->
     unit ->
     (Tool_metrics_series.t, string) result) ->
  ?models_metrics:
    (window_minutes:int ->
     bucket_minutes:int ->
     (Model_inference_metrics.aggregate, string) result) ->
  ?reads_keeper:(string -> bool) ->
  ?keeper_turn_census:
    (Workspace.config ->
     (Server_keeper_waiting_inventory.turns_waiting_typed, string) result) ->
  ?board_reader:Masc_board_handlers.Board_access.reader ->
  ?reads_attachment:(Attachment_store.t -> Attachment_store.meta -> bool) ->
  ?authz_state:Authz_state.t ->
  ?observer_instance_id:string ->
  ?usage_client:Graphql_hive_usage_report.client ->
  ?document_id:string ->
  ?allow_mutations:bool ->
  ?variables_json:Yojson.Safe.t ->
  ?operation_name:string ->
  query:string ->
  unit ->
  http_response
(** Like {!handle_query}, returning the unserialized {!Yojson.Basic.t} response
    together with precomputed [has_data] and [has_errors] flags so HTTP
    handlers can serialize, hash, and compress in a single CPU-pool job without
    re-parsing the encoded JSON string. [usage_client] is the client the
    request's headers name ({!usage_client_of_headers}); the usage record
    carries it when layer 3 is on. [document_id] is the id [query] was found
    by ({!document_id_of}), for the same record. *)

val handle_request_http :
  config:Workspace.config ->
  caller:Auth_gate.authenticated ->
  ?read_cache_stats:(unit -> cache_stats_snapshot) ->
  ?keeper_costs:(window_minutes:int -> (Keeper_cost_view.t, string) result) ->
  ?runtime_probe:(force:bool -> Runtime_probe_view.envelope) ->
  ?tool_series:
    (since_hours:float ->
     width:Tool_metrics_series.width ->
     ?utc_offset_min:int ->
     ?tool_name:string ->
     unit ->
     (Tool_metrics_series.t, string) result) ->
  ?models_metrics:
    (window_minutes:int ->
     bucket_minutes:int ->
     (Model_inference_metrics.aggregate, string) result) ->
  ?reads_keeper:(string -> bool) ->
  ?keeper_turn_census:
    (Workspace.config ->
     (Server_keeper_waiting_inventory.turns_waiting_typed, string) result) ->
  ?board_reader:Masc_board_handlers.Board_access.reader ->
  ?reads_attachment:(Attachment_store.t -> Attachment_store.meta -> bool) ->
  ?authz_state:Authz_state.t ->
  ?observer_instance_id:string ->
  ?usage_client:Graphql_hive_usage_report.client ->
  find_document:(string -> (string, Dashboard_graphql_documents.lookup_error) result) ->
  string ->
  http_response
(** Like {!handle_request}, returning {!http_response} for HTTP handlers.
    [usage_client] is as for {!handle_query_http}. *)

val handle_request :
  config:Workspace.config ->
  caller:Auth_gate.authenticated ->
  ?read_cache_stats:(unit -> cache_stats_snapshot) ->
  ?keeper_costs:(window_minutes:int -> (Keeper_cost_view.t, string) result) ->
  ?runtime_probe:(force:bool -> Runtime_probe_view.envelope) ->
  ?tool_series:
    (since_hours:float ->
     width:Tool_metrics_series.width ->
     ?utc_offset_min:int ->
     ?tool_name:string ->
     unit ->
     (Tool_metrics_series.t, string) result) ->
  ?models_metrics:
    (window_minutes:int ->
     bucket_minutes:int ->
     (Model_inference_metrics.aggregate, string) result) ->
  ?reads_keeper:(string -> bool) ->
  ?keeper_turn_census:
    (Workspace.config ->
     (Server_keeper_waiting_inventory.turns_waiting_typed, string) result) ->
  ?board_reader:Masc_board_handlers.Board_access.reader ->
  ?reads_attachment:(Attachment_store.t -> Attachment_store.meta -> bool) ->
  ?authz_state:Authz_state.t ->
  ?observer_instance_id:string ->
  find_document:(string -> (string, Dashboard_graphql_documents.lookup_error) result) ->
  string ->
  response
(** Parse a JSON HTTP POST body ([\{ "query": ..., "variables"?, "operationName"? \}]
    or [\{ "documentId": ..., ... \}]) and dispatch to {!handle_query}. A
    [documentId] is looked up with [find_document] ({!document_query});
    both fields together are refused ({!request_document}). Rejects
    non-object [variables]. *)

module For_testing : sig
  val with_memo_load_observer : (string -> unit) -> (unit -> 'a) -> 'a
  (** Observe per-request memoization cache misses ([label] is one of
      ["goals"], ["tasks"], ["task_goal_map"], ["verification_runs"],
      ["goal_verification_runs"], ["keeper_groups"], ["keeper_reader"]).
      Production never installs an observer. *)

  val response_cache_hit_count : unit -> int
  (** Total number of generation-stamped response cache hits since process
      start. *)

  val clear_response_cache : unit -> unit
  (** Clear the generation-stamped response cache between isolated tests. *)
end
