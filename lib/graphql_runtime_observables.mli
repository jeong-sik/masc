(** The [Query.runtimeObservables] projection and its GraphQL types. *)

val metric_names : string list
(** Metric families read together for one response. *)

type snapshot

val project :
  now:float ->
  stores:Otel_runtime_observables.store_observation list ->
  Otel_metric_store.metric list ->
  snapshot
(** Project a detached store read. Missing samples stay absent, including
    when a bus has a depth but no capacity or dropped count for that exact
    subscription. Label ordering is irrelevant to this join. *)

val make_field :
  read:('ctx -> (snapshot, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field
(** Build the field once with the schema. The caller authorizes each read. *)
