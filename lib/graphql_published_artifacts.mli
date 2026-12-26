(** Standalone GraphQL [Query.publishedArtifacts] and [Query.publishedArtifact]
    projections.

    Polymorphic in ['ctx] so it never depends on [Graphql_api] or
    [masc.server]. All disk/store I/O runs through
    {!Domain_pool_ref.submit_io_or_inline}. *)

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  }

type artifact_view
(** One [PublishedArtifact], the same on every path to it. *)

val require_human_member : authorized -> (unit, Gql_field_error.t) result
(** The check both root fields make after their permission row. *)

val load_published_artifact :
  authorized -> string -> artifact_view Graphql_node_ref.loaded
(** One artifact by its id. [Hidden] when there is none, [Failed] when its
    record cannot be read. The caller must have passed the row of
    [Query.publishedArtifact] and {!require_human_member}. *)

type 'ctx bundle =
  { query_fields : ('ctx, unit) Gql_field_error.Schema.field list
        (** Execute on a pool domain ([Graphql_execution.create]'s
            [pool_fields]): every field below them takes its value from what
            the root read. *)
  ; artifact_typ : ('ctx, artifact_view option) Gql_field_error.Schema.typ
  }

val make_bundle :
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  'ctx bundle
(** Builds [Query.publishedArtifacts] and [Query.publishedArtifact] once with
    the schema.
    - Enforces [CanReadState] via [authorize] and restricts both reads to active
      Human members ({!Auth_gate.is_human_member}, refusing [Player] and
      [Service] credentials in parity with REST).
    - Withholds host storage details (file paths and raw storage error causes)
      from callers other than active Admin browser sessions
      ({!Keeper_access.is_admin_session}).
    - Validates optional workspace preconditions ([expectedBasePath] and
      [expectedMascRoot]) against the active workspace and reports
      [workspaceMatched = true] only when both were supplied and verified. *)
