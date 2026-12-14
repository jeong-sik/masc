(** Operator inspection and grant management of registered local folders and
    S3 / Cloudflare R2 buckets. *)

val make_field :
  read:('ctx -> (string * Keeper_storage.inspection list, string) result) ->
  ('ctx, unit) Graphql.Schema.field
(** [read] must authorize the operator before accessing the registry. It
    returns the workspace base path with the folders, so each verified folder's
    disk can be measured and compared with the workspace's [.masc] disk. *)

type authorized =
  { config : Workspace.config
  ; reads_keeper : (string -> bool) option
  ; actor : string
  }

val make_grant_fields :
  authorize:('ctx -> parent:string -> field:string -> (authorized, string) result) ->
  ('ctx, unit) Graphql.Schema.field list * ('ctx, unit) Graphql.Schema.field list
(** Candidate, Add-on, and preset queries plus grant, preset-registration,
    S3/R2 registration/probe, and removal mutations. All require administrator
    access. Keeper operations also require a read judge. *)
