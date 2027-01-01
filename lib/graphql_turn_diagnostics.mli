(** Standalone GraphQL [Query.keeperTurnDiagnostics] field and types.

    Unifies the per-turn Keeper diagnostic reads for one exact [(keeper, turnRef)]:
    - [turnRecord] ([GET /api/v1/keepers/:name/turn-records?turn_ref=...])
    - [turnTranscript] ([GET /api/v1/keepers/:name/turn-transcript?turn_ref=...])
    - [cacheOutcome] ([GET /api/v1/keepers/:name/cache-outcome?turn_ref=...])
    - [providerInputManifest] ([GET /api/v1/keepers/:name/provider-input?turn_ref=...])
    - [providerInputPart] ([GET /api/v1/keepers/:name/provider-input/part?turn_ref=...&index=...])

    Each sub-field runs its store read lazily only when selected and returns a
    closed typed result union so absence, invalid index, and transient storage
    failures stay distinct without degrading sibling fields. Executes on a pool
    domain ([Graphql_execution.create]'s [pool_fields]) and is excluded from the
    cross-caller GraphQL response cache. *)

type authorized =
  { config : Workspace.config
  ; reads_keeper : string -> bool
  ; include_input_prompt_link : bool
  ; include_turn_evidence : bool
  }

val make_fields :
  authorize:
    ('ctx ->
    parent:string ->
    field:string ->
    (authorized, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** Builds all [KeeperTurnDiagnostics*] / [KeeperCacheOutcome*] /
    [KeeperProviderInput*] / [KeeperTurnTranscript*] GraphQL types and the
    [Query.keeperTurnDiagnostics] field once. *)
