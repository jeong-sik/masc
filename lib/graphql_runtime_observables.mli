(** The [Query.runtimeObservables] projection and its GraphQL types. *)

val make_field :
  read:('ctx -> (Otel_runtime_observables.store_observation list, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field
(** Build the field once with the schema. The caller authorizes each read. *)
