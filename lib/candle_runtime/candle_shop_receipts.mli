(** The buyer's committed purchases in the workspace Candle ledger. *)
type t =
  { seq : int  (** The 1-based position in the complete append-only ledger. *)
  ; at : Candle_time.t
  ; item : Keeper_portrait_item.t
  ; amount_milli : int
  }

val read : base_path:string -> buyer:Keeper_id.Keeper_name.t -> (t list, string) result
(** Newest first. The amount is the historical debit, including zero. Reading
    works after the shop closes or the buyer gives an item away. An invalid
    ledger is a read failure. *)
