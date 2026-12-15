(** Read-only GraphQL projection of the fleet Candle ledger
    ([Query.candleLedger], backing [/api/v1/candle/ledger]) and per-Goal Candle
    payout observation ([Query.goalCandle], backing
    [/api/v1/dashboard/goals/candle]).

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. Every milli-Candle monetary value is projected as a decimal
    [String!] so 63-bit OCaml integers and arbitrary-precision [Z.t] totals
    never overflow 32-bit GraphQL [Int]. Disk reads offload via
    {!Domain_pool_ref.submit_io_or_inline}. *)

type authorized =
  { config : Workspace.config
  }

val make_fields :
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** [make_fields ~authorize] returns [[ candleLedger; goalCandle ]].
    [authorize] must enforce [CanReadState] for [candleLedger] and [CanAdmin]
    for [goalCandle]. *)
