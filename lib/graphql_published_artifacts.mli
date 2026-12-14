(** Standalone GraphQL [Query.publishedArtifacts] and [Query.publishedArtifact]
    projections backing [/api/v1/published-artifacts] and
    [/api/v1/published-artifacts/:id].

    Polymorphic in ['ctx] so it never depends on [Graphql_api] or
    [masc.server]. All disk/store I/O runs through
    {!Domain_pool_ref.submit_io_or_inline}. *)

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  }

val make_fields :
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list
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
