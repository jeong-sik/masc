(** Standalone GraphQL [Query.globalSearch] field and types.

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. Every filesystem and store read runs via
    {!Domain_pool_ref.submit_io_or_inline}. *)

val make_fields :
  authorize:
    ('ctx ->
    parent:string ->
    field:string ->
    (Global_search.reader, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** Builds all [GlobalSearch*] GraphQL types and the [Query.globalSearch] field
    once with the schema. *)
