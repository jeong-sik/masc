(** Read-only currency observations. Decimal strings preserve exact amounts
    across native and JavaScript consumers. *)
type t =
  | Off
  | Disabled of { reason : string }
  | Ready of Candle_balance.supply

val to_json : t -> Yojson.Safe.t
