(** What an operator sees of each Keeper beyond the roster row: where it can be
    addressed on the Board, what it wears, and what it holds in Candle. *)

val add :
  candle:Candle_observe.t -> config:Workspace.config -> Yojson.Safe.t -> Yojson.Safe.t
(** Put [board_address], [portrait], [candle_balance_milli] and
    [candle_account_revision] on every Keeper row of a Gate roster answer, and
    beside the rows [candle] (the supply) and [candle_decay] (what a reader
    needs to compute the balances at a later time without reading again). All of
    them come from the one observation [candle]. The caller has checked that the
    reader is an operator. *)
