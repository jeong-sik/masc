(** Operator inspection and grant management of registered local folders. *)

val make_field :
  read:('ctx -> (Keeper_storage.inspection list, string) result) ->
  ('ctx, unit) Graphql.Schema.field
(** [read] must authorize the operator before accessing the registry. *)

val make_grant_fields :
  authorize:('ctx -> parent:string -> field:string ->
             (Workspace.config * (string -> bool) option, string) result) ->
  ('ctx, unit) Graphql.Schema.field list * ('ctx, unit) Graphql.Schema.field list
(** Candidate, Add-on, and preset queries plus grant, preset-registration, and
    removal mutations. All require administrator access. Keeper operations also
    require a read judge. *)
