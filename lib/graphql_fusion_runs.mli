(** Read-only GraphQL projection of the bounded in-memory Fusion run registry
    ([Query.fusionRuns], backing [/api/v1/dashboard/fusion-runs]) and per-run
    detail with Board evidence ([Query.fusionRun], backing
    [/api/v1/dashboard/fusion-runs/:id]).

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. Every read enforces [CanReadState], per-Keeper
    [reads_keeper] privacy (RFC [keeper-events-reach-their-readers] D6), and
    {!Masc_board_handlers.Board_access.reader} visibility via [authorize].
    Registry and Board reads offload via {!Domain_pool_ref.submit_io_or_inline}
    and share a single per-request observation across [fusionRuns] and
    [fusionRun] selections in the same GraphQL request. *)

type request

val create_request : ?registry:Fusion_run_registry.t -> unit -> request
(** Create once per GraphQL request (for a single caller/reader). Creating a
    request performs no I/O or locking. Defaults to
    {!Fusion_run_registry.global}. *)

type authorized =
  { request : request
  ; reader : Masc_board_handlers.Board_access.reader
  ; reads_keeper : string -> bool
  }

val make_fields :
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** [make_fields ~authorize] returns [[ fusionRuns; fusionRun ]].
    [authorize] must enforce [CanReadState] and fail closed when
    [reads_keeper] or [board_reader] is absent. *)
