(** Standalone GraphQL schema types and Query fields for:
    - [Query.verificationRequests]
    - [Query.skills]
    - [Query.worldMemory]

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. Blocking disk and SQLite reads offload via
    {!Domain_pool_ref.submit_io_or_inline}. *)

type authorized =
  { config : Workspace.config
  ; reads_keeper : string -> bool
  ; verification_page :
      Verification_requests_page.question -> (Verification_requests_page.page, string) result
      (** Answers one question once for the request. *)
  }

type 'ctx fields =
  { verification_requests_field : ('ctx, unit) Gql_field_error.Schema.field
  ; skills_field : ('ctx, unit) Gql_field_error.Schema.field
  ; world_memory_field : ('ctx, unit) Gql_field_error.Schema.field
  ; store_state_typ : ('ctx, World_memory_changes.store_state option) Gql_field_error.Schema.typ
  ; edge_kind_typ : ('ctx, World_memory_types.edge_kind option) Gql_field_error.Schema.typ
  ; observer_limits_typ : ('ctx, unit option) Gql_field_error.Schema.typ
  ; writer_typ :
      ('ctx, (string * Keeper_memory_writer_health.row) option)
      Gql_field_error.Schema.typ
  }

val make_fields :
  reviews:'ctx Graphql_world_memory_review.fields ->
  authorize:
    ('ctx ->
    parent:string ->
    field:string ->
    (authorized, Gql_field_error.t) result) ->
  'ctx fields
(** Builds all Verification Requests, World Memory, and Skills Catalog GraphQL
    types and returns the three [Query] fields individually so {!Graphql_api}
    can splice each field at its exact canonical schema position. [writer_typ]
    is the type of one Keeper's Memory writer, named by its Keeper. *)
