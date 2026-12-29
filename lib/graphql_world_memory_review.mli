(** The reader's private marks. Only the rows of the already authorized parent
    are considered. A null list means unavailable, never an empty checklist. *)
type 'ctx fields

val make
  :  reader:('ctx -> World_memory_review.reader option)
  -> start_mutation:('ctx -> field:string ->
       (World_memory_review.reader * (string -> bool), Gql_field_error.t) result)
  -> 'ctx fields

val current_field
  :  'ctx fields
  -> ('snapshot -> World_memory_view.t)
  -> ('ctx, 'snapshot) Gql_field_error.Schema.field

val history_field
  :  'ctx fields -> ('ctx, Memory_diff_projection.world_diff) Gql_field_error.Schema.field

val save_field : 'ctx fields -> ('ctx, unit) Gql_field_error.Schema.field
