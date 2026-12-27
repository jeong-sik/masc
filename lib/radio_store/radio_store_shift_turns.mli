(** Shared part of a completed assignment. Use the same cut and start
    ledger for totals, dialogue and the first return after a refusal. *)

val page :
  Radio_store_database.t -> Radio_store_shift_cut.t -> Radio_store_shift_log.t -> offset:int -> limit:int ->
  (Radio_store_fields.fields, string) result
