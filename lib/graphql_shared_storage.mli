(** Operator inspection of the local folders shared with Keepers. *)

val make_field :
  read:('ctx -> (Keeper_storage.inspection list, string) result) ->
  ('ctx, unit) Graphql.Schema.field
(** [read] must authorize the operator before accessing the registry. *)
