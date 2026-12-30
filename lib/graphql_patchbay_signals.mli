(** Filterable fields of an offered jack and of outputs declared by a draft.
    Both projections share the same GraphQL and producer types. *)
val fields :
  unit ->
  ('ctx, Patchbay_offered_jacks.out_jack_view) Gql_field_error.Schema.field
  * ('ctx, Patchbay_offered_jacks.out_jack_view) Gql_field_error.Schema.field
  * ('ctx, Graphql_patchbay_snapshot.snapshot_view) Gql_field_error.Schema.field
