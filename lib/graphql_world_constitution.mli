(** The Keeper-written norms of one workspace. [current] names the records
    held by the same fold that supplies the prompt, in that fold's order.
    Each [previous] points at a specific earlier record, even if an article
    id is reused. An unreadable or isolated move grants no new attribution. *)
val make_field :
  authorize:
    ('ctx ->
     (Workspace.config * (string -> bool), Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field
(** Board citations carry coordinates only. The reader must resolve a
    coordinate through [node] with the Board's own reader permissions. *)
