(** Receipts of background requests that a queued operation waits for. *)

type answer =
  (Keeper_chat_receipts.receipt_resolution_outcome, Keeper_owner_error.error) result -> unit

val arrived :
  Keeper_owner_actor.t -> request_id:string ->
  resolution:Keeper_semantic_execution.receipt_resolution -> answer:answer -> unit

val settle_lost :
  Keeper_owner_actor.t -> request_id:string -> retain:(unit -> (unit, string) result) ->
  answer:answer -> unit
(** [retain] writes the receipt that will not come, only while the entry is still
    pending. *)
