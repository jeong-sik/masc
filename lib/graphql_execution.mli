(** Execution after full document validation. A plan never captures request
    data, a caller, authorization decisions or resolved values. *)

module Schema = Gql_field_error.Schema

type 'ctx t
type 'ctx plan

val create :
  introspection:'ctx ->
  query_name:string ->
  mutation_name:string ->
  mutations:('ctx, unit) Schema.field list ->
  pool_fields:('ctx, unit) Schema.field list ->
  ('ctx, unit) Schema.field list ->
  'ctx t
(** Read each opaque query field's own declared name once, before serving
    requests. Reject duplicate names and unsupported introspection shapes.
    [pool_fields] are the query fields whose every resolver, down to the
    leaves, may run on a pool domain: none reads state that only the main
    domain may touch. Each must also be a query field. *)

val full_schema : 'ctx t -> 'ctx Schema.schema
(** The authority for introspection, validation and SDL generation. *)

val prepare :
  'ctx t ->
  find_fragment:(string -> Graphql_parser.fragment option) ->
  cacheable:(Graphql_parser.field -> bool) ->
  Graphql_parser.operation ->
  'ctx plan
(** Take a validated operation. Walk root selections through fragments by
    declared name. Include conditional fields for all variable values.
    Every occurrence must satisfy [cacheable] to allow response reuse. *)

val response_cache_fields : 'ctx plan -> string list
(** Empty disables response caching. Callers still authorize each request. *)

val runs_on_pool : 'ctx plan -> bool
(** Whether every root the operation selects is one of [create]'s
    [pool_fields]. The library resolves and assembles the whole response in one
    run of the calling fiber, so such an operation is executed as one pool
    job. *)

val schema_for_execution : 'ctx plan -> 'ctx Schema.schema
(** Use all fields for introspection, mutations and unrecognized selections.
    The caller always executes the original document and variables. *)
