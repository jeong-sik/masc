(** Read-only GraphQL projection of the fleet Candle ledger
    ([Query.candleLedger]) and per-Goal Candle payout observation
    ([Query.goalCandle]).

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. Every milli-Candle monetary value is projected as a decimal
    [String!] so 63-bit OCaml integers and arbitrary-precision [Z.t] totals
    never overflow 32-bit GraphQL [Int]. Disk reads offload via
    {!Domain_pool_ref.submit_io_or_inline}. *)

type request
val create_request : Workspace.config -> request
(** Create once per GraphQL request. The first authorized read captures
    the configuration, ledger and observation time for all Candle fields. *)

val make_fields :
  authorize:('ctx -> parent:string -> field:string -> (request, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** [make_fields ~authorize] returns [[ candleLedger; goalCandle ]].
    [authorize] must enforce [CanReadState] for [candleLedger] and [CanAdmin]
    for [goalCandle].

    Both execute on a pool domain ([Graphql_execution.create]'s [pool_fields]):
    every field below them takes its value from what the root read. *)
