(** Operator inspection and grant management of registered local folders. *)

val make_field :
  read:('ctx -> (Keeper_storage.inspection list, string) result) ->
  ('ctx, unit) Graphql.Schema.field
(** [read] must authorize the operator before accessing the registry. *)

val make_grant_fields :
  authorize:('ctx -> parent:string -> field:string ->
             (string * (string -> bool), string) result) ->
  ('ctx, unit) Graphql.Schema.field * ('ctx, unit) Graphql.Schema.field
(** Candidate query and single-grant mutation. [authorize] supplies the
    workspace base and the current request's Keeper read judge. *)
