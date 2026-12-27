(** The plan of a single backlog or archived task. Both inspection results
    share the same GraphQL types. The task ID comes from the observed task. *)
val make_field :
  authorize:('ctx -> parent:string -> field:string -> (Workspace.config, Gql_field_error.t) result) ->
  task_id_of:('task -> string) ->
  parent:string ->
  ('ctx, 'task) Gql_field_error.Schema.field
