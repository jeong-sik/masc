(** A nested field of the authorized [Query.verificationSpecs] result.
    [read] is evaluated only if the caller selects Rocq evidence. *)
val make_field :
  read:('parent -> Dashboard_rocq.t) -> ('ctx, 'parent) Gql_field_error.Schema.field
