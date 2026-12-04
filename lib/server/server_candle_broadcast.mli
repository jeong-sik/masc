(** Tells roster readers which Keepers' rows a Candle ledger append moved.
    A row shows the Keeper's portrait, and to an operator its
    balance and account revision, all read from the ledger. The ledger library
    knows neither Keepers' rows nor SSE, so the server installs its append
    observer here. Every nonempty batch announces the Candle ledger dataset. A moved half-life sends
    {!Keeper_row_broadcast.roster_changed}; otherwise each touched Keeper gets
    {!Keeper_row_broadcast.changed}. *)

val announce : Candle_event.t list -> unit

val install : unit -> unit

val start_shop_receipts : sw:Eio.Switch.t -> base_path:string -> unit
(** Publish a buyer-free dataset change when receipt pages or their availability change. *)
